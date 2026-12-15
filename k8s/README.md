# Arquitectura de seguridad corporativa open source en Kubernetes

Despliegue del documento *Arquitectura de seguridad corporativa open source.pdf*: 12 herramientas en
4 capas, con las interconexiones, la segmentación Zero Trust y la hoja de ruta por fases.

```
                          Internet
                             │  443
                 ┌───────────▼───────────┐   (fuera del clúster)
                 │ OPNsense ×2 (CARP)    │   Firewall · VLAN · VPN · Suricata IPS
                 └───────────┬───────────┘
 ════════════════════════════▼════════════════ clúster Kubernetes (Calico = reglas entre zonas)
 DMZ        perimetro   BunkerWeb (WAF/TLS) ──► apps · Keycloak · GitLab
 SERVIDORES identidad   Keycloak ×2 + PostgreSQL        ◄── todos los logins (OIDC)
            secretos    OpenBao ×3 (Raft)               ◄── runners · apps · Restic (8200)
            apps        aplicación (imágenes firmadas, Kyverno)
 BBDD       bbdd        PostgreSQL (solo desde apps)
 GESTIÓN    gestion     Guacamole + guacd (único SSH/RDP, graba sesiones)
 BACKUP     backup      rest-server append-only         ◄── clientes Restic (8000)
 SEGURIDAD  wazuh       indexer · managers · dashboard  ◄── agentes 1514/1515 · syslog 514
            soc         Shuffle (backend, frontend, orborus, OpenSearch)
            sensores    DaemonSet agente Wazuh + Suricata IDS en TODOS los nodos
 DESARROLLO desarrollo  GitLab CE (repo, CI, registro)
            runners     runner aislado: SAST · Trivy · kaniko · ZAP · Cosign
            despliegue  runner de producción (solo ramas protegidas)
            pruebas     entorno de pruebas (objetivo de ZAP)
```

## Requisitos

| | perfil `lab` | perfil `ha` |
|---|---|---|
| Nodos | 1 control-plane + 1 worker (todas las zonas) | 1 + 7 workers (uno por zona, 3 de servidores) |
| Réplicas | 1 de cada | Keycloak 2 · OpenBao 3 · BunkerWeb 2 · Kyverno 3 |
| RAM del host | ~14 GB para las 6 fases | ~28 GB |

Necesita Docker accesible para su usuario (kind), `git`, `openssl`, `python3`, `envsubst` y `curl`.
Si faltan `kubectl`, `helm` o `kind`, el script los instala en `~/.local/bin` y comprueba su sha256.

## Uso

```bash
./deploy.sh up                 # todo: clúster + fases 0..6
./deploy.sh up 0 2 3           # solo base, perímetro e identidad (equipos con poca RAM)
./deploy.sh fase 4             # una fase suelta
./deploy.sh verificar          # prueba la segmentación entre zonas
./deploy.sh acceso             # port-forward a las consolas (hace de VPN + bastión)
./deploy.sh wazuh-hook <url>   # conectar Wazuh con el webhook de un workflow de Shuffle
PROFILE=ha ./deploy.sh up      # clúster de 8 nodos
CLUSTER_MODE=existente ./deploy.sh up   # usa el contexto actual de kubectl
```

Toda la configuración se puede fijar en un `config.env` junto al script (dominio, versiones, perfil…).

## Fases (hoja de ruta del documento)

Cada fase termina con una prueba, como pide el documento:

| Fase | Despliega | Prueba al terminar |
|---|---|---|
| 0 base | zonas, default-deny + flujos permitidos, CA interna, secretos, DNS `*.dominio → BunkerWeb` | — |
| 1 visibilidad | Wazuh, agente en cada nodo, Suricata, syslog 514, retención 12 meses | agentes conectados (`agent_control -l`) |
| 2 perímetro | BunkerWeb (único publicado), app y BD de ejemplo | el WAF bloquea una inyección SQL (403) |
| 3 identidad | Keycloak (realm `corp`, MFA obligatorio, 6 clientes OIDC), Guacamole sin `guacadmin` | OIDC publicado; `/admin` no publicado |
| 4 recuperación | OpenBao (init 5/3, KV, auth k8s+OIDC, transit, auditoría) + Restic | copia y restauración reales |
| 5 código | GitLab (OIDC), 2 runners, OpenBao↔GitLab (JWT), proyecto `demo-app` con la pipeline | — |
| 6 automatización | Shuffle, integración Wazuh→Shuffle, Kyverno + clave Cosign de OpenBao | — |

OpenBao se instala en la fase 4 (el documento lo pone en la 5) porque Restic lee de él las credenciales.

## Interconexiones implementadas

| Flujo del documento | Cómo se implementa |
|---|---|
| Todo envía registros a Wazuh | agente DaemonSet que lee `/var/log/containers/*` (BunkerWeb, Keycloak, OpenBao, auditoría de GitLab, Restic) y `eve.json` de Suricata; Service NodePort 514 para OPNsense y equipos de red |
| Wazuh → Shuffle | bloque `<integration>shuffle` en `ossec.conf`, solo nivel ≥ 12 |
| Shuffle → OPNsense, Keycloak, Wazuh, GitLab | NetworkPolicy de salida; cliente `shuffle-automation` en Keycloak con `manage-users` |
| Todas las consolas → Keycloak | clientes OIDC: guacamole, gitlab, openbao, wazuh, shuffle |
| OpenBao → runners, apps, Restic | auth `kubernetes` (Restic, apps) y auth `jwt` con los ID tokens de GitLab CI |
| Cosign | clave `transit/keys/cosign` de OpenBao (la privada no sale nunca); Kyverno verifica en `apps` |
| Solo Guacamole hace SSH/RDP | NetworkPolicy: únicamente `gestion` tiene salida a 22/3389 |
| Runners sin acceso a producción | NetworkPolicy + RBAC: `ci-jobs` solo edita `pruebas`; `deployer` solo `apps` y solo con ramas protegidas |
| Restic 3-2-1 + inmutable | rest-server `--append-only --private-repos`; `OFFSITE_REPO` para la 3.ª copia |

## Ficheros

```
deploy.sh                    orquestador
cluster/kind-{lab,ha}.yaml   nodos del clúster
manifests/00-base            namespaces (zonas) y NetworkPolicies
manifests/10-perimetro       BunkerWeb
manifests/20-identidad       Keycloak + realm corp
manifests/30-gestion         Guacamole
manifests/40-secretos        valores Helm de OpenBao
manifests/50-backup          rest-server, CronJobs de Restic y sus scripts
manifests/60-soc             sensores (agente Wazuh, Suricata), Shuffle, ajustes de Wazuh
manifests/70-devsecops       GitLab, runners, política de Kyverno
manifests/80-apps            aplicación y BD de ejemplo
ci/                          pipeline DevSecOps y app de ejemplo (se suben a GitLab)
opnsense/README.md           VLAN y reglas del firewall perimetral
.estado/                     (se crea) CA, secretos, claves de OpenBao: protéjalo
```

## Pasos manuales y límites

- **OPNsense** no corre en Kubernetes: ver `opnsense/README.md`.
- **Claves de OpenBao**: `.estado/openbao-init.json` contiene las 5 claves y el token raíz. Repártalas
  entre varias personas y borre el fichero. En producción, use desellado automático (`seal "transit"` o un KMS).
- **WebAuthn para administradores**: el usuario `secadmin` tiene la acción obligatoria de registrar
  una llave; para *exigirla* en cada login, cree en Keycloak un flujo condicional por grupo `sec-admins`.
- **SSO de Wazuh y Shuffle**: los clientes OIDC ya existen en Keycloak; falta activarlos en el
  plugin de seguridad de OpenSearch (Wazuh) y en *Admin › SSO* (Shuffle).
- **Flujos de Shuffle** (bloquear IP, desactivar cuenta, aislar equipo, abrir incidencia): se crean
  en su editor; después, `./deploy.sh wazuh-hook <url>`.
- **Revisión a cuatro ojos**: GitLab CE protege `main` (sin push directo, fusión por MR), pero
  "el autor no puede aprobar" es de pago; hágalo por norma o con una regla de pipeline.
- **Cifrado de disco (LUKS)** de los nodos de BBDD: se configura en el sistema operativo.
- **Kyverno** arranca en `Audit`: pase a `KYVERNO_ACTION=Enforce` cuando la primera imagen firmada
  esté en producción.
- **Credenciales por defecto de Wazuh** (`indexer-cred`, `dashboard-cred`, `wazuh-api-cred`): cámbielas.
- **OpenVAS** (opcional en el documento) no se incluye.

### Puntos sin probar en un clúster real

Los manifiestos se han validado como YAML/JSON, pero no se han desplegado. Hay que revisar sobre
todo estas suposiciones sobre proyectos externos:

- `wazuh-kubernetes`: rutas de los scripts de certificados, `wazuh_conf/{master,worker}.conf`, etiquetas
  `app: wazuh-manager` / `node-type`, y los nombres `wazuh-indexer-0` y `wazuh-manager-master-0`.
- Shuffle en Kubernetes (`IS_KUBERNETES` de orborus): es la pieza menos madura; se puede llevar
  a una VM con docker-compose sin cambiar el resto.
- Variables de la imagen `bunkerweb-all-in-one` y de Guacamole 1.5.5; clave `admissionController.caCertificates`
  del chart de Kyverno.
