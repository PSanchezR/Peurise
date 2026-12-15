#!/usr/bin/env bash
# =============================================================================================
#  Arquitectura de seguridad corporativa open source — despliegue en Kubernetes
#
#  Implementa en un clúster Kubernetes las 4 capas del documento y sus interconexiones:
#    Capa 1 Perímetro ....... BunkerWeb (WAF/proxy/TLS) + Suricata (IDS) + Calico (segmentación)
#                             [OPNsense queda fuera del clúster: ver opnsense/README.md]
#    Capa 2 Red interna ..... Keycloak (SSO+MFA) · Guacamole (bastión) · Restic (rest-server)
#    Capa 3 SOC ............. Wazuh (SIEM/EDR) · Shuffle (SOAR)
#    Capa 4 DevSecOps ....... GitLab CE + runners · Trivy · ZAP · OpenBao · Cosign (+Kyverno)
#
#  Fases (hoja de ruta del documento: primero ver, después controlar, por último automatizar):
#    0 base           namespaces/zonas, segmentación Zero Trust, CA interna, secretos, DNS
#    1 visibilidad    Wazuh + agentes en todos los nodos + Suricata + retención 12 meses
#    2 perimetro      BunkerWeb como único punto publicado + aplicación y BD de ejemplo
#    3 identidad      Keycloak (realm corp, MFA, clientes OIDC) + Guacamole
#    4 recuperacion   OpenBao (init, desellado, KV, auth k8s/oidc, transit) + Restic 3-2-1
#    5 codigo         GitLab CE (OIDC) + runners aislados + OpenBao<->GitLab (JWT) + proyecto demo
#    6 automatizacion Shuffle + integración Wazuh->Shuffle + Cosign/Kyverno
#
#  Uso:  ./deploy.sh ayuda
# =============================================================================================
set -Eeuo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MAN="$DIR/manifests"
STATE="$DIR/.estado"                     # secretos generados, CA, claves de OpenBao (chmod 700)
BIN="$HOME/.local/bin"
export PATH="$BIN:$PATH"

# ------------------------------------------------------------------ configuración (sobrescribible)
[[ -f "$DIR/config.env" ]] && source "$DIR/config.env"

: "${PROFILE:=lab}"                      # lab | ha
: "${CLUSTER_MODE:=kind}"                # kind | existente (usa el contexto actual de kubectl)
: "${CLUSTER_NAME:=totalsec}"
: "${DOMAIN:=corp.local}"
: "${KYVERNO_ACTION:=Audit}"             # Audit | Enforce (Enforce tras la primera imagen firmada)
: "${SYSLOG_ALLOWED_CIDR:=0.0.0.0/0}"    # restrínjase a las VLAN de red/perímetro
: "${SHUFFLE_MIN_LEVEL:=12}"
: "${SHUFFLE_HOOK_URL:=http://shuffle-backend.soc.svc.cluster.local:5001/api/v1/hooks/webhook_PENDIENTE}"
: "${OFFSITE_REPO:=}"                    # p. ej. s3:https://s3.proveedor.com/bucket/restic (3ª copia)

# Versiones
: "${KIND_VERSION:=v0.27.0}"
: "${KUBECTL_VERSION:=v1.32.3}"
: "${HELM_VERSION:=v3.17.2}"
: "${CALICO_VERSION:=v3.29.3}"
: "${WAZUH_VERSION:=v4.12.0}"
: "${WAZUH_AGENT_VERSION:=4.12.0-1}"
: "${BUNKERWEB_VERSION:=1.6.2}"
: "${KEYCLOAK_VERSION:=26.2}"
: "${POSTGRES_VERSION:=16-alpine}"
: "${GUACAMOLE_VERSION:=1.5.5}"
: "${OPENBAO_VERSION:=2.2.0}"
: "${RESTIC_VERSION:=0.17.3}"
: "${REST_SERVER_VERSION:=0.13.0}"
: "${SURICATA_VERSION:=7.0}"
: "${SURICATA_IFACE:=eth0}"
: "${SHUFFLE_VERSION:=latest}"
: "${SHUFFLE_OPENSEARCH_VERSION:=2.14.0}"
: "${GITLAB_VERSION:=17.11.1-ce.0}"

if [[ "$PROFILE" == "ha" ]]; then
  : "${BUNKERWEB_REPLICAS:=2}" "${KEYCLOAK_REPLICAS:=2}" "${OPENBAO_REPLICAS:=3}" "${KYVERNO_REPLICAS:=3}"
  : "${GITLAB_PUMA_WORKERS:=2}" "${GITLAB_DATA_SIZE:=100Gi}" "${BACKUP_SIZE:=200Gi}"
else
  : "${BUNKERWEB_REPLICAS:=1}" "${KEYCLOAK_REPLICAS:=1}" "${OPENBAO_REPLICAS:=1}" "${KYVERNO_REPLICAS:=1}"
  : "${GITLAB_PUMA_WORKERS:=0}" "${GITLAB_DATA_SIZE:=20Gi}" "${BACKUP_SIZE:=20Gi}"
fi

ZONAS=(dmz gestion servidores bbdd backup seguridad desarrollo runners)
NAMESPACES=(perimetro identidad secretos gestion backup soc sensores desarrollo runners despliegue pruebas apps bbdd)

# Variables que se sustituyen en las plantillas (el resto de "$" se respeta)
RENDER_VARS="DOMAIN KUBE_DNS_IP BUNKERWEB_VERSION BUNKERWEB_REPLICAS WAZUH_AGENT_VERSION SURICATA_VERSION
SURICATA_IFACE POSTGRES_VERSION KEYCLOAK_VERSION GUACAMOLE_VERSION OPENBAO_VERSION OPENBAO_REPLICAS
RESTIC_VERSION REST_SERVER_VERSION BACKUP_SIZE KUBECTL_VERSION SHUFFLE_VERSION SHUFFLE_OPENSEARCH_VERSION
GITLAB_VERSION GITLAB_PUMA_WORKERS GITLAB_DATA_SIZE GITLAB_OIDC_SECRET OPENBAO_OIDC_SECRET WAZUH_OIDC_SECRET
SHUFFLE_OIDC_SECRET SHUFFLE_KC_SECRET SECADMIN_INITIAL_PASSWORD RUNNER_RELEASE RUNNER_NS RUNNER_SA
KYVERNO_ACTION COSIGN_PUBLIC_KEY_INDENTED SYSLOG_ALLOWED_CIDR SHUFFLE_HOOK_URL SHUFFLE_MIN_LEVEL"

# ------------------------------------------------------------------ utilidades
C_OK=$'\e[32m'; C_W=$'\e[33m'; C_E=$'\e[31m'; C_B=$'\e[1;36m'; C_0=$'\e[0m'
log()   { printf '%s[%s]%s %s\n' "$C_B" "$(date +%H:%M:%S)" "$C_0" "$*"; }
ok()    { printf '  %s✔%s %s\n' "$C_OK" "$C_0" "$*"; }
warn()  { printf '  %s⚠ %s%s\n' "$C_W" "$*" "$C_0" >&2; }
die()   { printf '%s✘ %s%s\n' "$C_E" "$*" "$C_0" >&2; exit 1; }
trap 'die "Error en la línea $LINENO: $BASH_COMMAND"' ERR

need() { command -v "$1" >/dev/null 2>&1 || die "Falta '$1'. $2"; }

render() {   # render <fichero>  -> stdout
  local list; list="$(for v in $RENDER_VARS; do printf '${%s} ' "$v"; done)"
  ( for v in $RENDER_VARS; do export "$v=${!v-}"; done; envsubst "$list" < "$1" )
}
apply_tpl() { render "$1" | kubectl apply -f - >/dev/null; ok "aplicado $(basename "$1")"; }

ksecret() {  # ksecret <ns> <nombre> clave=valor...
  local ns=$1 name=$2; shift 2
  local args=(); for kv in "$@"; do args+=("--from-literal=$kv"); done
  kubectl -n "$ns" create secret generic "$name" "${args[@]}" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
}

wait_rollout() {  # wait_rollout <ns> <tipo/nombre> [timeout]
  log "Esperando a $2 ($1)…"
  kubectl -n "$1" rollout status "$2" --timeout="${3:-10m}" >/dev/null && ok "$2 listo"
}

root_token() { python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["root_token"])' "$STATE/openbao-init.json"; }

gen() { openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c "${1:-32}"; }

# ------------------------------------------------------------------ secretos persistentes
load_secrets() {
  mkdir -p "$STATE"; chmod 700 "$STATE"
  local f="$STATE/secretos.env"
  if [[ ! -f "$f" ]]; then
    log "Generando secretos en $f (guárdelos en lugar seguro)"
    umask 077
    cat > "$f" <<EOF
KEYCLOAK_ADMIN_PASSWORD=$(gen 24)
KEYCLOAK_DB_PASSWORD=$(gen)
GUACAMOLE_DB_PASSWORD=$(gen)
SECADMIN_INITIAL_PASSWORD=$(gen 20)
GITLAB_OIDC_SECRET=$(gen)
OPENBAO_OIDC_SECRET=$(gen)
WAZUH_OIDC_SECRET=$(gen)
SHUFFLE_OIDC_SECRET=$(gen)
SHUFFLE_KC_SECRET=$(gen)
GITLAB_ROOT_PASSWORD=$(gen 24)
GITLAB_BOOT_TOKEN=glpat-$(gen 24)
RESTIC_REPO_PASSWORD=$(gen 40)
REST_USER=restic
REST_PASS=$(gen)
APPDB_PASSWORD=$(gen)
SHUFFLE_ADMIN_PASSWORD=$(gen 20)
SHUFFLE_API_KEY=$(python3 -c 'import uuid;print(uuid.uuid4())')
SHUFFLE_ENCRYPTION_MODIFIER=$(gen)
EOF
  fi
  set -a; source "$f"; set +a
}

# ------------------------------------------------------------------ herramientas
cmd_herramientas() {
  mkdir -p "$BIN"
  local arch; arch=$(uname -m); [[ $arch == x86_64 ]] && arch=amd64; [[ $arch == aarch64 ]] && arch=arm64
  local tmp; tmp=$(mktemp -d)
  if ! command -v kubectl >/dev/null; then
    log "Instalando kubectl $KUBECTL_VERSION"
    curl -fsSLo "$tmp/kubectl" "https://dl.k8s.io/release/$KUBECTL_VERSION/bin/linux/$arch/kubectl"
    echo "$(curl -fsSL "https://dl.k8s.io/release/$KUBECTL_VERSION/bin/linux/$arch/kubectl.sha256")  $tmp/kubectl" | sha256sum -c - >/dev/null
    install -m 755 "$tmp/kubectl" "$BIN/kubectl"; ok kubectl
  fi
  if ! command -v helm >/dev/null; then
    log "Instalando helm $HELM_VERSION"
    curl -fsSLo "$tmp/helm.tgz" "https://get.helm.sh/helm-$HELM_VERSION-linux-$arch.tar.gz"
    echo "$(curl -fsSL "https://get.helm.sh/helm-$HELM_VERSION-linux-$arch.tar.gz.sha256sum" | awk '{print $1}')  $tmp/helm.tgz" | sha256sum -c - >/dev/null
    tar -xzf "$tmp/helm.tgz" -C "$tmp"; install -m 755 "$tmp/linux-$arch/helm" "$BIN/helm"; ok helm
  fi
  if [[ $CLUSTER_MODE == kind ]] && ! command -v kind >/dev/null; then
    log "Instalando kind $KIND_VERSION"
    curl -fsSLo "$tmp/kind" "https://kind.sigs.k8s.io/dl/$KIND_VERSION/kind-linux-$arch"
    echo "$(curl -fsSL "https://kind.sigs.k8s.io/dl/$KIND_VERSION/kind-linux-$arch.sha256sum" | awk '{print $1}')  $tmp/kind" | sha256sum -c - >/dev/null
    install -m 755 "$tmp/kind" "$BIN/kind"; ok kind
  fi
  rm -rf "$tmp"
  for t in envsubst openssl python3 git curl; do need "$t" "Instálelo con apt."; done
}

# ------------------------------------------------------------------ clúster
check_recursos() {
  local mem; mem=$(awk '/MemTotal/{printf "%d", $2/1024/1024}' /proc/meminfo)
  local min=14; [[ $PROFILE == ha ]] && min=28
  if (( mem < min )); then
    warn "El host tiene ${mem} GB de RAM; el perfil '$PROFILE' completo necesita ~${min} GB."
    warn "Despliegue por fases (p. ej. './deploy.sh up 0 2 3') o use un clúster existente."
  fi
}

cmd_cluster() {
  cmd_herramientas
  if [[ $CLUSTER_MODE == kind ]]; then
    need docker "Instale Docker."
    docker info >/dev/null 2>&1 || die "Docker no responde. Pruebe: sudo systemctl start docker && sudo usermod -aG docker \$USER (y vuelva a iniciar sesión)."
    check_recursos
    if ! kind get clusters 2>/dev/null | grep -qx "$CLUSTER_NAME"; then
      log "Creando clúster kind '$CLUSTER_NAME' (perfil $PROFILE)"
      # inotify: muchos pods leyendo ficheros (agente Wazuh, Suricata…)
      sudo -n sysctl -qw fs.inotify.max_user_instances=1024 fs.inotify.max_user_watches=1048576 2>/dev/null \
        || warn "No se pudo subir fs.inotify.* (requiere sudo); si fallan pods, ejecútelo a mano."
      kind create cluster --name "$CLUSTER_NAME" --config "$DIR/cluster/kind-$PROFILE.yaml" --wait 0s
    fi
    kubectl config use-context "kind-$CLUSTER_NAME" >/dev/null
  fi
  kubectl cluster-info >/dev/null || die "No hay acceso al clúster (kubectl)."

  # CNI con soporte completo de NetworkPolicy
  if ! kubectl -n kube-system get ds calico-node >/dev/null 2>&1; then
    if [[ $CLUSTER_MODE == kind ]]; then
      log "Instalando Calico $CALICO_VERSION (segmentación entre zonas)"
      kubectl apply -f "https://raw.githubusercontent.com/projectcalico/calico/$CALICO_VERSION/manifests/calico.yaml" >/dev/null
      kubectl -n kube-system rollout status ds/calico-node --timeout=10m >/dev/null && ok calico
    else
      warn "No se detecta Calico: compruebe que el CNI del clúster aplica NetworkPolicy (Calico/Cilium)."
    fi
  fi
  kubectl wait --for=condition=Ready nodes --all --timeout=10m >/dev/null
  etiquetar_nodos
}

etiquetar_nodos() {
  log "Etiquetando nodos por zona"
  mapfile -t workers < <(kubectl get nodes -l '!node-role.kubernetes.io/control-plane' -o name)
  [[ ${#workers[@]} -eq 0 ]] && mapfile -t workers < <(kubectl get nodes -o name)
  if kubectl get nodes -l sec.corp/zona-dmz=true -o name | grep -q . && [[ ${FORZAR_ETIQUETAS:-0} != 1 ]]; then
    ok "los nodos ya tienen zonas asignadas (FORZAR_ETIQUETAS=1 para rehacer)"; return
  fi
  local lbl
  if (( ${#workers[@]} >= 7 )); then
    # w0 dmz+gestion · w1 seguridad · w2..w4 servidores (w2 +bbdd, w3 +backup) · w5 desarrollo · w6 runners
    kubectl label --overwrite "${workers[0]}" sec.corp/zona-dmz=true sec.corp/zona-gestion=true >/dev/null
    kubectl label --overwrite "${workers[1]}" sec.corp/zona-seguridad=true >/dev/null
    kubectl label --overwrite "${workers[2]}" sec.corp/zona-servidores=true sec.corp/zona-bbdd=true >/dev/null
    kubectl label --overwrite "${workers[3]}" sec.corp/zona-servidores=true sec.corp/zona-backup=true >/dev/null
    kubectl label --overwrite "${workers[4]}" sec.corp/zona-servidores=true >/dev/null
    kubectl label --overwrite "${workers[5]}" sec.corp/zona-desarrollo=true >/dev/null
    kubectl label --overwrite "${workers[6]}" sec.corp/zona-runners=true >/dev/null
    kubectl taint --overwrite "${workers[6]}" sec.corp/runners=true:NoSchedule >/dev/null
    ok "7 nodos de zona (runners aislados con taint)"
  else
    lbl=(); for z in "${ZONAS[@]}"; do lbl+=("sec.corp/zona-$z=true"); done
    for w in "${workers[@]}"; do kubectl label --overwrite "$w" "${lbl[@]}" >/dev/null; done
    warn "Solo ${#workers[@]} worker(s): todas las zonas comparten nodo (laboratorio). Aislamiento solo lógico."
  fi
}

# ------------------------------------------------------------------ FASE 0: base
pki() {
  [[ -f "$STATE/ca.crt" && -f "$STATE/wildcard.crt" ]] && return
  log "Creando CA interna y certificado *.$DOMAIN"
  openssl req -x509 -newkey rsa:4096 -sha256 -days 3650 -nodes -subj "/O=Corp/CN=Corp Root CA" \
    -keyout "$STATE/ca.key" -out "$STATE/ca.crt" 2>/dev/null
  openssl req -newkey rsa:2048 -nodes -subj "/O=Corp/CN=*.$DOMAIN" \
    -keyout "$STATE/wildcard.key" -out "$STATE/wildcard.csr" 2>/dev/null
  printf 'subjectAltName=DNS:*.%s,DNS:%s\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n' "$DOMAIN" "$DOMAIN" > "$STATE/wildcard.ext"
  openssl x509 -req -in "$STATE/wildcard.csr" -CA "$STATE/ca.crt" -CAkey "$STATE/ca.key" -CAcreateserial \
    -days 825 -sha256 -extfile "$STATE/wildcard.ext" -out "$STATE/wildcard.crt" 2>/dev/null
  chmod 600 "$STATE"/*.key
}

np_baseline() {  # default-deny + DNS en cada namespace de la arquitectura
  for ns in "${NAMESPACES[@]}"; do
    cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: default-deny, namespace: $ns }
spec: { podSelector: {}, policyTypes: [Ingress, Egress] }
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: allow-dns, namespace: $ns }
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
    - to: [ { namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: kube-system } }, podSelector: { matchLabels: { k8s-app: kube-dns } } } ]
      ports: [ { port: 53, protocol: UDP }, { port: 53, protocol: TCP } ]
EOF
  done
  ok "default-deny + DNS en ${#NAMESPACES[@]} zonas"
}

coredns_rewrite() {
  # *.DOMAIN dentro del clúster -> BunkerWeb (mismo camino y mismo certificado que desde fuera)
  local cf; cf=$(kubectl -n kube-system get cm coredns -o jsonpath='{.data.Corefile}')
  grep -q "sec.corp" <<<"$cf" && return
  local dom_re="${DOMAIN//./\\.}"
  python3 - "$dom_re" <<'PY' > "$STATE/Corefile"
import sys, subprocess
dom = sys.argv[1]
cf = subprocess.check_output(["kubectl","-n","kube-system","get","cm","coredns","-o","jsonpath={.data.Corefile}"]).decode()
rule = f"    # sec.corp: nombres públicos -> BunkerWeb\n    rewrite name regex (.*)\\.{dom} bunkerweb.perimetro.svc.cluster.local answer auto\n"
cf = cf.replace("    ready\n", "    ready\n" + rule, 1)
print(cf, end="")
PY
  kubectl -n kube-system create cm coredns --from-file=Corefile="$STATE/Corefile" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n kube-system rollout restart deploy/coredns >/dev/null
  ok "CoreDNS: *.$DOMAIN -> BunkerWeb"
}

fase0() {
  log "FASE 0 · Base: zonas, segmentación, CA, secretos"
  kubectl apply -f "$MAN/00-base/namespaces.yaml" >/dev/null; ok "namespaces (zonas)"
  np_baseline
  kubectl apply -f "$MAN/00-base/networkpolicies.yaml" >/dev/null; ok "flujos permitidos entre zonas"
  pki
  kubectl -n perimetro create secret tls corp-wildcard-tls --cert="$STATE/wildcard.crt" --key="$STATE/wildcard.key" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  for ns in desarrollo secretos runners despliegue; do
    kubectl -n "$ns" create cm corp-ca --from-file=ca.crt="$STATE/ca.crt" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  done
  ksecret identidad keycloak-db   password="$KEYCLOAK_DB_PASSWORD"
  ksecret identidad keycloak-admin password="$KEYCLOAK_ADMIN_PASSWORD"
  ksecret gestion   guacamole-db  password="$GUACAMOLE_DB_PASSWORD"
  ksecret backup    rest-server-auth username="$REST_USER" password="$REST_PASS"
  ksecret bbdd      appdb password="$APPDB_PASSWORD"
  ksecret desarrollo gitlab-root root-password="$GITLAB_ROOT_PASSWORD"
  ksecret soc shuffle admin-password="$SHUFFLE_ADMIN_PASSWORD" api-key="$SHUFFLE_API_KEY" encryption-modifier="$SHUFFLE_ENCRYPTION_MODIFIER"
  ok "secretos de Kubernetes"
  coredns_rewrite
}

# ------------------------------------------------------------------ FASE 1: visibilidad (Wazuh)
wazuh_repo() {
  local repo="$STATE/wazuh-kubernetes"
  if [[ ! -d "$repo" ]]; then
    log "Descargando wazuh-kubernetes $WAZUH_VERSION"
    git clone -q --depth 1 -b "$WAZUH_VERSION" https://github.com/wazuh/wazuh-kubernetes.git "$repo"
  fi
  # Certificados internos del indexer y del panel (scripts oficiales)
  if ! ls "$repo/wazuh/certs/indexer_cluster/"*.pem >/dev/null 2>&1; then
    (cd "$repo/wazuh/certs/indexer_cluster" && bash ./generate_certs.sh >/dev/null 2>&1)
    (cd "$repo/wazuh/certs/dashboard_http"  && bash ./generate_certs.sh >/dev/null 2>&1)
    ok "certificados de Wazuh"
  fi
  # StorageClass del entorno local -> provisionador de kind
  local sc="$repo/envs/local-env/storage-class.yaml"
  if [[ $CLUSTER_MODE == kind && -f "$sc" ]]; then
    local scname; scname=$(awk '/^  name:/{print $2; exit}' "$sc")
    cat > "$sc" <<EOF
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: ${scname:-wazuh-storage}
provisioner: rancher.io/local-path
reclaimPolicy: Delete
volumeBindingMode: WaitForFirstConsumer
EOF
  fi
  # ossec.conf del manager: syslog 514 + integración con Shuffle + respuesta activa
  local extra; extra=$(render "$MAN/60-soc/wazuh-manager-extra.xml")
  for conf in "$repo"/wazuh/wazuh_managers/wazuh_conf/{master,worker}.conf; do
    [[ -f "$conf" ]] || { warn "no existe $conf (¿cambió la estructura del repo?)"; continue; }
    python3 - "$conf" "$extra" <<'PY'
import sys, re
p, extra = sys.argv[1], sys.argv[2]
s = open(p).read()
s = re.sub(r"\s*<!-- ======== sec.corp.*?<!-- =+ -->\n", "\n", s, flags=re.S)  # idempotente
i = s.rfind("</ossec_config>")
s = s[:i] + extra + "\n" + s[i:]
open(p, "w").write(s)
PY
  done
  # Overlay propio: fija los pods de Wazuh en la zona de seguridad
  mkdir -p "$STATE/wazuh-overlay"
  cat > "$STATE/wazuh-overlay/kustomization.yaml" <<'EOF'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../wazuh-kubernetes/envs/local-env
patches:
  - target: { kind: StatefulSet }
    patch: |
      - op: add
        path: /spec/template/spec/nodeSelector
        value: { sec.corp/zona-seguridad: "true" }
  - target: { kind: Deployment }
    patch: |
      - op: add
        path: /spec/template/spec/nodeSelector
        value: { sec.corp/zona-seguridad: "true" }
EOF
}

fase1() {
  log "FASE 1 · Visibilidad: Wazuh + agentes + Suricata"
  wazuh_repo
  kubectl apply -k "$STATE/wazuh-overlay" >/dev/null; ok "Wazuh (indexer, managers, dashboard)"
  kubectl apply -f "$MAN/60-soc/wazuh-networkpolicies.yaml" >/dev/null
  kubectl apply -f "$MAN/60-soc/wazuh-servicios-externos.yaml" >/dev/null; ok "entrada de agentes externos y syslog"
  log "Esperando a Wazuh (puede tardar 10-15 min la primera vez)…"
  kubectl -n wazuh wait --for=condition=Ready pod --all --timeout=25m >/dev/null && ok "Wazuh listo"

  # Contraseña de alta de agentes -> sensores
  local authd; authd=$(kubectl -n wazuh get secret wazuh-authd-pass -o jsonpath='{.data.authd\.pass}' | base64 -d)
  ksecret sensores wazuh-authd-pass authd.pass="$authd"
  apply_tpl "$MAN/60-soc/sensores.yaml"
  kubectl -n sensores rollout status ds/wazuh-agent --timeout=10m >/dev/null && ok "agente de Wazuh en todos los nodos"
  kubectl -n sensores rollout status ds/suricata --timeout=5m >/dev/null && ok "Suricata (IDS) en todos los nodos"
  kubectl -n sensores create job --from=cronjob/suricata-update suricata-update-inicial >/dev/null 2>&1 || true

  # Retención de 12 meses en el indexer (ISM)
  local ipass; ipass=$(kubectl -n wazuh get secret indexer-cred -o jsonpath='{.data.password}' 2>/dev/null | base64 -d || echo SecretPassword)
  kubectl -n wazuh exec wazuh-indexer-0 -- curl -sk -u "admin:$ipass" -X PUT \
    "https://localhost:9200/_plugins/_ism/policies/retencion-12-meses" -H 'Content-Type: application/json' -d '{
    "policy": { "description": "Conservar alertas 12 meses", "default_state": "activo",
      "states": [
        { "name": "activo", "actions": [], "transitions": [ { "state_name": "borrar", "conditions": { "min_index_age": "365d" } } ] },
        { "name": "borrar", "actions": [ { "delete": {} } ], "transitions": [] } ],
      "ism_template": [ { "index_patterns": ["wazuh-alerts-*", "wazuh-archives-*"], "priority": 100 } ] } }' >/dev/null \
    && ok "retención de registros: 12 meses" || warn "no se pudo crear la política ISM (créela desde el panel)"
  warn "Cambie las credenciales por defecto de Wazuh (secretos indexer-cred, dashboard-cred, wazuh-api-cred)."

  # Prueba de la fase: agentes conectados
  sleep 30
  kubectl -n wazuh exec wazuh-manager-master-0 -- /var/ossec/bin/agent_control -l 2>/dev/null | sed 's/^/    /' || true
}

# ------------------------------------------------------------------ FASE 2: perímetro
kind_nodes_trust() {
  # Los nodos (containerd) deben confiar en la CA y resolver registry./gitlab. -> BunkerWeb
  [[ $CLUSTER_MODE == kind ]] || { warn "Clúster existente: añada la CA y registry.$DOMAIN a los nodos a mano."; return; }
  local ip; ip=$(kubectl -n perimetro get svc bunkerweb -o jsonpath='{.spec.clusterIP}')
  for n in $(kind get nodes --name "$CLUSTER_NAME"); do
    docker cp "$STATE/ca.crt" "$n:/usr/local/share/ca-certificates/corp-ca.crt"
    docker exec "$n" sh -c "update-ca-certificates >/dev/null 2>&1; sed -i '/# sec.corp/d' /etc/hosts; \
      echo '$ip registry.$DOMAIN gitlab.$DOMAIN sso.$DOMAIN # sec.corp' >> /etc/hosts; systemctl restart containerd"
  done
  ok "nodos: CA interna + registry.$DOMAIN"
}

fase2() {
  log "FASE 2 · Perímetro y segmentación: BunkerWeb + producción de ejemplo"
  KUBE_DNS_IP=$(kubectl -n kube-system get svc kube-dns -o jsonpath='{.spec.clusterIP}')
  apply_tpl "$MAN/10-perimetro/bunkerweb.yaml"
  apply_tpl "$MAN/80-apps/apps.yaml"
  wait_rollout perimetro deploy/bunkerweb
  wait_rollout apps deploy/demo-app
  wait_rollout bbdd sts/appdb
  kind_nodes_trust

  # Prueba de la fase: acceso legítimo permitido y ataque bloqueado por el WAF
  if [[ $CLUSTER_MODE == kind ]]; then
    local r1 r2
    r1=$(curl -s -o /dev/null -w '%{http_code}' --cacert "$STATE/ca.crt" --resolve "app.$DOMAIN:443:127.0.0.1" "https://app.$DOMAIN/" || true)
    r2=$(curl -s -o /dev/null -w '%{http_code}' --cacert "$STATE/ca.crt" --resolve "app.$DOMAIN:443:127.0.0.1" "https://app.$DOMAIN/?id=1%27%20OR%20%271%27=%271" || true)
    [[ $r2 == 403 ]] && ok "WAF bloquea inyección SQL (HTTP $r2)" || warn "WAF: respuesta $r2 a la inyección (esperado 403)"
    ok "acceso legítimo a https://app.$DOMAIN -> HTTP $r1 (el antibot puede responder con un desafío)"
  fi
}

# ------------------------------------------------------------------ FASE 3: identidad
fase3() {
  log "FASE 3 · Identidad: Keycloak (SSO + MFA) y Guacamole (bastión)"
  render "$MAN/20-identidad/realm-corp.json" > "$STATE/realm-corp.json"
  kubectl -n identidad create secret generic keycloak-realm --from-file=realm-corp.json="$STATE/realm-corp.json" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  rm -f "$STATE/realm-corp.json"
  apply_tpl "$MAN/20-identidad/keycloak.yaml"
  wait_rollout identidad sts/keycloak-postgres
  wait_rollout identidad deploy/keycloak 15m
  if (( KEYCLOAK_REPLICAS > 1 )); then
    kubectl -n identidad scale deploy/keycloak --replicas="$KEYCLOAK_REPLICAS" >/dev/null
    wait_rollout identidad deploy/keycloak 15m
  fi
  apply_tpl "$MAN/30-gestion/guacamole.yaml"
  wait_rollout gestion sts/guacamole-postgres
  wait_rollout gestion deploy/guacamole

  # Prueba de la fase: el descubrimiento OIDC responde a través de BunkerWeb
  if [[ $CLUSTER_MODE == kind ]]; then
    curl -sf --cacert "$STATE/ca.crt" --resolve "sso.$DOMAIN:443:127.0.0.1" \
      "https://sso.$DOMAIN/realms/corp/.well-known/openid-configuration" >/dev/null \
      && ok "OIDC de Keycloak publicado por BunkerWeb" || warn "no responde https://sso.$DOMAIN/realms/corp"
    local adm; adm=$(curl -s -o /dev/null -w '%{http_code}' --cacert "$STATE/ca.crt" --resolve "sso.$DOMAIN:443:127.0.0.1" "https://sso.$DOMAIN/admin/" || true)
    [[ $adm != 200 ]] && ok "consola /admin de Keycloak NO publicada (HTTP $adm)" || warn "/admin publicada en Internet"
  fi
  warn "Primer acceso: usuario 'secadmin' con la contraseña temporal SECADMIN_INITIAL_PASSWORD de $STATE/secretos.env"
}

# ------------------------------------------------------------------ FASE 4: recuperación (OpenBao + Restic)
openbao_init() {
  helm repo add openbao https://openbao.github.io/openbao-helm >/dev/null 2>&1 || true
  helm repo update openbao >/dev/null
  render "$MAN/40-secretos/openbao-values.yaml" > "$STATE/openbao-values.yaml"
  helm upgrade --install openbao openbao/openbao -n secretos -f "$STATE/openbao-values.yaml" --wait=false >/dev/null
  ok "OpenBao (helm)"
  log "Esperando a los pods de OpenBao…"
  for i in $(seq 0 $((OPENBAO_REPLICAS-1))); do
    kubectl -n secretos wait --for=jsonpath='{.status.phase}'=Running "pod/openbao-$i" --timeout=10m >/dev/null
  done

  local st; st=$(kubectl -n secretos exec openbao-0 -- bao status -format=json 2>/dev/null || true)
  local inited; inited=$(python3 -c 'import json,sys;print(json.loads(sys.argv[1])["initialized"])' "$st" 2>/dev/null || echo desconocido)
  if [[ $inited == False ]]; then
    log "Inicializando OpenBao (5 claves, umbral 3)"
    umask 077
    kubectl -n secretos exec openbao-0 -- bao operator init -key-shares=5 -key-threshold=3 -format=json > "$STATE/openbao-init.json"
    warn "Claves de desellado y token raíz en $STATE/openbao-init.json: repártalas entre varias personas y borre el fichero."
  fi
  [[ -f "$STATE/openbao-init.json" ]] || die "OpenBao ya estaba inicializado y no existe $STATE/openbao-init.json"
  mapfile -t keys < <(python3 -c 'import json,sys;[print(k) for k in json.load(open(sys.argv[1]))["unseal_keys_b64"][:3]]' "$STATE/openbao-init.json")
  for i in $(seq 0 $((OPENBAO_REPLICAS-1))); do
    for try in $(seq 1 30); do
      if kubectl -n secretos exec "openbao-$i" -- bao status -format=json 2>/dev/null | grep -q '"sealed": false'; then break; fi
      for k in "${keys[@]}"; do kubectl -n secretos exec "openbao-$i" -- bao operator unseal "$k" >/dev/null 2>&1 || true; done
      sleep 5
    done
    ok "openbao-$i desellado"
  done
}

openbao_config() {
  log "Configurando OpenBao: KV, auditoría, auth kubernetes/oidc, transit"
  local ca; ca=$(cat "$STATE/ca.crt")
  kubectl -n secretos exec -i openbao-0 -- env BAO_TOKEN="$(root_token)" BAO_ADDR=http://127.0.0.1:8200 \
    REST_USER="$REST_USER" REST_PASS="$REST_PASS" RESTIC_PW="$RESTIC_REPO_PASSWORD" APPDB_PW="$APPDB_PASSWORD" \
    OIDC_SECRET="$OPENBAO_OIDC_SECRET" DOMAIN="$DOMAIN" CA_PEM="$ca" sh -s <<'EOF'
set -e
has() { bao "$1" list 2>/dev/null | grep -q "^$2/"; }
has secrets secret || bao secrets enable -path=secret kv-v2
has secrets transit || bao secrets enable transit
has audit stdout || bao audit enable -path=stdout file file_path=stdout     # -> logs -> Wazuh
bao kv put secret/restic repo_password="$RESTIC_PW" rest_user="$REST_USER" rest_pass="$REST_PASS" >/dev/null
bao kv put secret/apps/appdb password="$APPDB_PW" >/dev/null
bao read transit/keys/cosign >/dev/null 2>&1 || bao write -f transit/keys/cosign type=ecdsa-p256 >/dev/null

bao policy write restic - <<P
path "secret/data/restic" { capabilities = ["read"] }
P
bao policy write raft-snapshot - <<P
path "sys/storage/raft/snapshot" { capabilities = ["read"] }
P
bao policy write app-read - <<P
path "secret/data/apps/*" { capabilities = ["read"] }
P
bao policy write ci-read - <<P
path "secret/data/ci/*" { capabilities = ["read"] }
P
bao policy write cosign-sign - <<P
path "transit/sign/cosign"     { capabilities = ["update"] }
path "transit/sign/cosign/*"   { capabilities = ["update"] }
path "transit/keys/cosign"     { capabilities = ["read"] }
P
bao policy write admin - <<P
path "*" { capabilities = ["create","read","update","delete","list","sudo"] }
P

has auth kubernetes || bao auth enable kubernetes
bao write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc >/dev/null
bao write auth/kubernetes/role/restic bound_service_account_names=restic-backup \
  bound_service_account_namespaces=identidad,bbdd,gestion,secretos policies=restic ttl=15m >/dev/null
bao write auth/kubernetes/role/restic-openbao bound_service_account_names=restic-backup \
  bound_service_account_namespaces=secretos policies=restic,raft-snapshot ttl=15m >/dev/null
bao write auth/kubernetes/role/restic-gitlab bound_service_account_names=restic-gitlab \
  bound_service_account_namespaces=desarrollo policies=restic ttl=30m >/dev/null
bao write auth/kubernetes/role/demo-app bound_service_account_names=demo-app \
  bound_service_account_namespaces=apps policies=app-read ttl=1h >/dev/null

# Login de personas con Keycloak (grupo sec-admins -> política admin)
has auth oidc || bao auth enable oidc
if bao write auth/oidc/config oidc_discovery_url="https://sso.$DOMAIN/realms/corp" \
     oidc_discovery_ca_pem="$CA_PEM" oidc_client_id=openbao oidc_client_secret="$OIDC_SECRET" \
     default_role=sec-admins >/dev/null; then
  bao write auth/oidc/role/sec-admins - >/dev/null <<J
{ "user_claim": "preferred_username", "groups_claim": "groups", "policies": ["admin"],
  "bound_claims": { "groups": ["sec-admins"] }, "oidc_scopes": ["openid","profile","email"],
  "allowed_redirect_uris": ["http://localhost:8200/ui/vault/auth/oidc/oidc/callback","http://localhost:8250/oidc/callback"],
  "ttl": "8h" }
J
  echo "oidc-ok"
else
  echo "oidc-pendiente"
fi
EOF
  ok "OpenBao configurado"
}

fase4() {
  log "FASE 4 · Recuperación: OpenBao (secretos) + Restic (3-2-1, copia inmutable)"
  warn "OpenBao se adelanta a esta fase porque Restic lee de él las credenciales del repositorio."
  openbao_init
  openbao_config
  for ns in identidad bbdd gestion secretos; do
    kubectl -n "$ns" create sa restic-backup --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  done
  for ns in identidad bbdd gestion secretos desarrollo; do
    kubectl -n "$ns" create cm restic-scripts --from-file="$MAN/50-backup/scripts" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  done
  apply_tpl "$MAN/50-backup/rest-server.yaml"
  wait_rollout backup sts/rest-server
  # Los CronJobs de GitLab se crean ya, aunque GitLab llegue en la fase 5
  apply_tpl "$MAN/50-backup/restic-clientes.yaml"

  if [[ -n "$OFFSITE_REPO" ]]; then
    warn "OFFSITE_REPO definido: programe 'restic copy' desde el bastión hacia $OFFSITE_REPO (3ª copia fuera de la sede)."
  else
    warn "Sin OFFSITE_REPO: falta la copia fuera de la sede de la regla 3-2-1."
  fi

  # Prueba de la fase: copia + restauración reales
  log "Prueba: copia de la BD de la aplicación y restauración"
  kubectl -n bbdd delete job restic-prueba-manual restic-restauracion-manual --ignore-not-found >/dev/null
  kubectl -n bbdd create job --from=cronjob/restic-appdb restic-prueba-manual >/dev/null
  kubectl -n bbdd wait --for=condition=complete job/restic-prueba-manual --timeout=5m >/dev/null \
    && kubectl -n bbdd logs job/restic-prueba-manual -c restic | grep RESTIC_RESULT | sed 's/^/    /'
  kubectl -n bbdd create job --from=cronjob/restic-prueba-restauracion restic-restauracion-manual >/dev/null
  kubectl -n bbdd wait --for=condition=complete job/restic-restauracion-manual --timeout=5m >/dev/null \
    && kubectl -n bbdd logs job/restic-restauracion-manual | grep RESTORE_TEST | sed 's/^/    /' \
    || warn "la prueba de restauración no terminó: kubectl -n bbdd logs job/restic-restauracion-manual"
}

# ------------------------------------------------------------------ FASE 5: código (GitLab)
gitlab_api() {  # gitlab_api <método> <ruta> [args curl…]  (desde dentro del pod, sin pasar por la red)
  local m=$1 p=$2; shift 2
  kubectl -n desarrollo exec -i deploy/gitlab -c gitlab -- curl -sf -X "$m" \
    -H "PRIVATE-TOKEN: $GITLAB_BOOT_TOKEN" -H "X-Forwarded-Proto: https" "http://localhost/api/v4$p" "$@"
}
jget() { python3 -c 'import json,sys;d=json.load(sys.stdin);print(eval("d"+sys.argv[1]))' "$1"; }

gitlab_runner() {  # gitlab_runner <release> <ns> <sa> <tags> <solo_protegidas>
  local rel=$1 ns=$2 sa=$3 tags=$4 prot=$5
  if ! kubectl -n "$ns" get secret "$rel-token" >/dev/null 2>&1; then
    local args=(-d runner_type=instance_type -d "tag_list=$tags" -d "description=$rel")
    [[ $prot == si ]] && args+=(-d run_untagged=false -d locked=true -d access_level=ref_protected)
    local tok; tok=$(gitlab_api POST /user/runners "${args[@]}" | jget '["token"]')
    ksecret "$ns" "$rel-token" runner-token="$tok" runner-registration-token=""
  fi
  kubectl -n "$ns" create secret generic gitlab-runner-certs \
    --from-file="gitlab.$DOMAIN.crt=$STATE/ca.crt" --from-file="registry.$DOMAIN.crt=$STATE/ca.crt" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  RUNNER_RELEASE=$rel RUNNER_NS=$ns RUNNER_SA=$sa render "$MAN/70-devsecops/runner-values.yaml" > "$STATE/$rel-values.yaml"
  helm upgrade --install "$rel" gitlab/gitlab-runner -n "$ns" -f "$STATE/$rel-values.yaml" >/dev/null
  ok "runner $rel ($tags) en $ns"
}

gitlab_proyecto_demo() {
  gitlab_api GET "/projects/root%2Fdemo-app" >/dev/null 2>&1 && return
  local pid; pid=$(gitlab_api POST /projects -d name=demo-app -d visibility=private -d only_allow_merge_if_pipeline_succeeds=true \
    -d remove_source_branch_after_merge=true | jget '["id"]')
  # Primer commit con la pipeline DevSecOps y la aplicación
  DOMAIN="$DOMAIN" python3 - "$DIR/ci" "$(render "$DIR/ci/.gitlab-ci.yml")" <<'PY' > "$STATE/commit.json"
import json, os, sys
base, ci = sys.argv[1], sys.argv[2]
acts = [{"action": "create", "file_path": ".gitlab-ci.yml", "content": ci}]
for f in ["Dockerfile", "index.html", "k8s/pruebas.yaml"]:
    acts.append({"action": "create", "file_path": f, "content": open(os.path.join(base, f)).read()})
print(json.dumps({"branch": "main", "commit_message": "Pipeline DevSecOps inicial", "actions": acts}))
PY
  gitlab_api POST "/projects/$pid/repository/commits" -H 'Content-Type: application/json' --data-binary @- < "$STATE/commit.json" >/dev/null
  rm -f "$STATE/commit.json"
  # Rama main protegida: nadie empuja directamente; se fusiona por MR
  gitlab_api DELETE "/projects/$pid/protected_branches/main" >/dev/null 2>&1 || true
  gitlab_api POST "/projects/$pid/protected_branches" -d name=main -d push_access_level=0 -d merge_access_level=40 >/dev/null
  # Deploy token de solo lectura del registro -> imagePullSecret en pruebas, apps y kyverno
  local dt; dt=$(gitlab_api POST "/projects/$pid/deploy_tokens" -d name=pull -d 'scopes[]=read_registry')
  local u p; u=$(jget '["username"]' <<<"$dt"); p=$(jget '["token"]' <<<"$dt")
  for ns in pruebas apps kyverno; do
    kubectl create ns "$ns" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
    kubectl -n "$ns" create secret docker-registry registry-corp --docker-server="registry.$DOMAIN" \
      --docker-username="$u" --docker-password="$p" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  done
  kubectl -n apps patch sa demo-app -p '{"imagePullSecrets":[{"name":"registry-corp"}]}' >/dev/null
  ok "proyecto root/demo-app con pipeline DevSecOps"
}

fase5() {
  log "FASE 5 · Código: GitLab CE + runners aislados + OpenBao para CI"
  apply_tpl "$MAN/70-devsecops/gitlab.yaml"
  wait_rollout desarrollo deploy/gitlab 25m
  log "Arranque inicial de GitLab: token de servicio y ajustes"
  kubectl -n desarrollo exec deploy/gitlab -c gitlab -- env BOOT_TOKEN="$GITLAB_BOOT_TOKEN" gitlab-rails runner '
    u = User.find_by_username("root")
    t = u.personal_access_tokens.find_by(name: "deploy-bootstrap") ||
        u.personal_access_tokens.build(name: "deploy-bootstrap", scopes: [:api, :create_runner], expires_at: 7.days.from_now)
    t.set_token(ENV["BOOT_TOKEN"]); t.save!
    ApplicationSetting.current.update!(signup_enabled: false)
  ' >/dev/null && ok "GitLab: registro abierto desactivado; token de despliegue (caduca en 7 días)"

  kubectl apply -f "$MAN/70-devsecops/runners.yaml" >/dev/null
  helm repo add gitlab https://charts.gitlab.io >/dev/null 2>&1 || true
  helm repo update gitlab >/dev/null
  gitlab_runner gitlab-runner      runners    ci-jobs  k8s         no
  gitlab_runner gitlab-runner-prod despliegue deployer prod-deploy si

  # OpenBao confía en los ID tokens de los pipelines de GitLab
  kubectl -n secretos exec -i openbao-0 -- env BAO_TOKEN="$(root_token)" BAO_ADDR=http://127.0.0.1:8200 \
    DOMAIN="$DOMAIN" CA_PEM="$(cat "$STATE/ca.crt")" sh -s <<'EOF2' \
    && ok "OpenBao <- GitLab CI (JWT): roles cosign-signer y ci" || warn "no se pudo configurar auth/gitlab en OpenBao"
set -e
bao auth list | grep -q '^gitlab/' || bao auth enable -path=gitlab jwt
bao write auth/gitlab/config oidc_discovery_url="https://gitlab.$DOMAIN" bound_issuer="https://gitlab.$DOMAIN" \
  oidc_discovery_ca_pem="$CA_PEM" >/dev/null
bao write auth/gitlab/role/cosign-signer - >/dev/null <<J
{ "role_type": "jwt", "user_claim": "user_login", "bound_audiences": ["openbao"],
  "bound_claims": { "ref_protected": "true" }, "policies": ["cosign-sign", "ci-read"], "token_ttl": "10m" }
J
bao write auth/gitlab/role/ci - >/dev/null <<J
{ "role_type": "jwt", "user_claim": "user_login", "bound_audiences": ["openbao"],
  "policies": ["ci-read"], "token_ttl": "10m" }
J
EOF2

  gitlab_proyecto_demo
}

# ------------------------------------------------------------------ FASE 6: automatización
fase6() {
  log "FASE 6 · Automatización: Shuffle + Wazuh->Shuffle + Cosign/Kyverno"
  apply_tpl "$MAN/60-soc/shuffle.yaml"
  wait_rollout soc sts/shuffle-opensearch
  wait_rollout soc deploy/shuffle-backend
  wait_rollout soc deploy/shuffle-frontend

  # Wazuh -> Shuffle
  wazuh_repo
  kubectl apply -k "$STATE/wazuh-overlay" >/dev/null && ok "integración Wazuh->Shuffle (nivel >= $SHUFFLE_MIN_LEVEL)"
  [[ $SHUFFLE_HOOK_URL == *PENDIENTE* ]] && warn "Cree en Shuffle un workflow con trigger Webhook y ejecute: ./deploy.sh wazuh-hook <URL>"

  # Kyverno + política de imágenes firmadas
  helm repo add kyverno https://kyverno.github.io/kyverno/ >/dev/null 2>&1 || true
  helm repo update kyverno >/dev/null
  helm upgrade --install kyverno kyverno/kyverno -n kyverno --create-namespace \
    --set admissionController.replicas="$KYVERNO_REPLICAS" \
    --set-file admissionController.caCertificates.data="$STATE/ca.crt" --wait --timeout 10m >/dev/null
  ok "Kyverno"
  local pub; pub=$(kubectl -n secretos exec openbao-0 -- env BAO_TOKEN="$(root_token)" BAO_ADDR=http://127.0.0.1:8200 \
    bao read -format=json transit/keys/cosign | python3 -c 'import json,sys;k=json.load(sys.stdin)["data"]["keys"];print(k[max(k,key=int)]["public_key"])')
  printf '%s\n' "$pub" > "$STATE/cosign.pub"
  COSIGN_PUBLIC_KEY_INDENTED=$(sed 's/^/                      /' "$STATE/cosign.pub")
  apply_tpl "$MAN/70-devsecops/kyverno-policy.yaml"
  ok "política: solo imágenes firmadas en producción (modo $KYVERNO_ACTION)"
}

# ------------------------------------------------------------------ comandos auxiliares
cmd_verificar() {
  log "Verificación de la segmentación (Zero Trust)"
  probar() {  # probar <ns> <destino> <puerto> <esperado: OK|BLOQUEADO>
    local r
    r=$(kubectl -n "$1" run "np-test-$RANDOM" --rm -i --restart=Never --image=busybox:1.36 --quiet \
        --overrides='{"spec":{"automountServiceAccountToken":false}}' -- \
        sh -c "nc -z -w 3 $2 $3 && echo OK || echo BLOQUEADO" 2>/dev/null | tail -1)
    if [[ $r == "$4" ]]; then ok "$1 -> $2:$3 = $r"; else warn "$1 -> $2:$3 = ${r:-?} (esperado $4)"; fi
  }
  probar apps      appdb.bbdd.svc.cluster.local 5432 OK
  probar runners   appdb.bbdd.svc.cluster.local 5432 BLOQUEADO
  probar runners   demo-app.apps.svc.cluster.local 8080 BLOQUEADO
  probar pruebas   keycloak.identidad.svc.cluster.local 8080 BLOQUEADO
  probar bbdd      demo-app.apps.svc.cluster.local 8080 BLOQUEADO
  probar apps      rest-server.backup.svc.cluster.local 8000 BLOQUEADO
  probar bbdd      rest-server.backup.svc.cluster.local 8000 OK
}

cmd_estado() {
  kubectl get nodes -L sec.corp/zona-dmz,sec.corp/zona-servidores,sec.corp/zona-seguridad,sec.corp/zona-desarrollo,sec.corp/zona-runners
  for ns in "${NAMESPACES[@]}" wazuh kyverno; do
    echo; echo "== $ns"; kubectl -n "$ns" get pods -o wide 2>/dev/null | cut -c1-120 || true
  done
}

cmd_acceso() {
  log "Accesos de administración (sustituyen a VPN + bastión en el laboratorio). Ctrl+C para cerrar."
  cat <<EOF
  Añada a /etc/hosts:  127.0.0.1 app.$DOMAIN sso.$DOMAIN gitlab.$DOMAIN registry.$DOMAIN
  Importe la CA en el navegador: $STATE/ca.crt

  Público (por BunkerWeb):  https://app.$DOMAIN  https://sso.$DOMAIN/realms/corp/account  https://gitlab.$DOMAIN
  Gestión:
    Guacamole ........ http://localhost:8080/guacamole/   (login con Keycloak)
    Keycloak admin ... http://localhost:8180/admin/       (cuenta de emergencia 'emergencia')
    OpenBao .......... http://localhost:8200/ui/          (método OIDC, rol sec-admins)
    Wazuh ............ https://localhost:8443/
    Shuffle .......... http://localhost:3001/             (socadmin)
  Contraseñas: $STATE/secretos.env
EOF
  local pids=()
  kubectl -n gestion   port-forward svc/guacamole       8080:8080 >/dev/null 2>&1 & pids+=($!)
  kubectl -n identidad port-forward svc/keycloak        8180:8080 >/dev/null 2>&1 & pids+=($!)
  kubectl -n secretos  port-forward svc/openbao         8200:8200 >/dev/null 2>&1 & pids+=($!)
  kubectl -n wazuh     port-forward svc/dashboard       8443:443  >/dev/null 2>&1 & pids+=($!)
  kubectl -n soc       port-forward svc/shuffle-frontend 3001:80  >/dev/null 2>&1 & pids+=($!)
  trap 'kill "${pids[@]}" 2>/dev/null; exit 0' INT TERM
  wait
}

cmd_wazuh_hook() {
  [[ -n "${1:-}" ]] || die "Uso: ./deploy.sh wazuh-hook <URL del webhook de Shuffle>"
  SHUFFLE_HOOK_URL="$1"
  sed -i '/^SHUFFLE_HOOK_URL=/d' "$DIR/config.env" 2>/dev/null || true
  echo "SHUFFLE_HOOK_URL=$1" >> "$DIR/config.env"
  wazuh_repo
  kubectl apply -k "$STATE/wazuh-overlay" >/dev/null
  kubectl -n wazuh rollout restart sts/wazuh-manager-master sts/wazuh-manager-worker >/dev/null 2>&1 || true
  ok "Wazuh enviará las alertas de nivel >= $SHUFFLE_MIN_LEVEL a $1"
}

cmd_destruir() {
  read -r -p "Esto borra el clúster '$CLUSTER_NAME' y TODOS sus datos. Escriba el nombre para confirmar: " r
  [[ $r == "$CLUSTER_NAME" ]] || die "Cancelado"
  if [[ $CLUSTER_MODE == kind ]]; then kind delete cluster --name "$CLUSTER_NAME"
  else for ns in "${NAMESPACES[@]}" wazuh kyverno; do kubectl delete ns "$ns" --ignore-not-found --wait=false; done; fi
  warn "Se conserva $STATE (CA, secretos, claves de OpenBao). Bórrelo a mano si ya no lo necesita."
}

ayuda() {
  sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'
  cat <<EOF

Comandos:
  herramientas            instala kubectl, helm y kind en ~/.local/bin (con verificación sha256)
  cluster                 crea el clúster kind (o prepara el existente), Calico y etiquetas de zona
  up [fases…]             cluster + fases indicadas (por defecto 0 1 2 3 4 5 6)
  fase <n>                ejecuta solo una fase (0-6)
  verificar               prueba la segmentación entre zonas
  estado                  nodos y pods por zona
  acceso                  abre los port-forward de administración
  wazuh-hook <url>        conecta las alertas de Wazuh con un webhook de Shuffle
  destruir                elimina el clúster

Variables (o fichero config.env): PROFILE=lab|ha  CLUSTER_MODE=kind|existente  DOMAIN=corp.local
  KYVERNO_ACTION=Audit|Enforce  SHUFFLE_HOOK_URL  OFFSITE_REPO  y las *_VERSION
Perfil actual: $PROFILE · modo: $CLUSTER_MODE · dominio: $DOMAIN
EOF
}

# ------------------------------------------------------------------ main
main() {
  local cmd=${1:-ayuda}; shift || true
  case "$cmd" in
    herramientas) cmd_herramientas ;;
    cluster)      cmd_cluster ;;
    up)
      cmd_cluster; load_secrets
      local fases=("$@"); [[ ${#fases[@]} -eq 0 ]] && fases=(0 1 2 3 4 5 6)
      [[ " ${fases[*]} " == *" 0 "* ]] || fase0
      for f in "${fases[@]}"; do "fase$f"; done
      [[ " ${fases[*]} " == *" 2 "* ]] && cmd_verificar
      log "Despliegue terminado. Siguiente paso: ./deploy.sh acceso"
      ;;
    fase)         load_secrets; "fase${1:?indique la fase 0-6}" ;;
    verificar)    cmd_verificar ;;
    estado)       cmd_estado ;;
    acceso)       load_secrets; cmd_acceso ;;
    wazuh-hook)   load_secrets; cmd_wazuh_hook "${1:-}" ;;
    destruir)     cmd_destruir ;;
    ayuda|-h|--help) ayuda ;;
    *) die "Comando desconocido: $cmd (./deploy.sh ayuda)" ;;
  esac
}
main "$@"
