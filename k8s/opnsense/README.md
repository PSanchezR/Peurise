# OPNsense: perímetro fuera del clúster

OPNsense es un sistema FreeBSD dedicado: no corre como contenedor en Kubernetes. Según el documento
va en **2 equipos físicos o virtuales en alta disponibilidad (CARP)**, delante del clúster. Dentro
del clúster, Calico aplica las mismas reglas de zona con NetworkPolicies (`manifests/00-base/networkpolicies.yaml`).

## VLAN / zonas

| VLAN | Zona | Correspondencia en Kubernetes |
|---|---|---|
| 10 | DMZ | nodo `sec.corp/zona-dmz` · ns `perimetro` (BunkerWeb) |
| 20 | Servidores | nodos `zona-servidores` · ns `identidad`, `secretos`, `apps` |
| 30 | Bases de datos | nodo `zona-bbdd` · ns `bbdd` |
| 40 | Gestión | nodo `zona-gestion` · ns `gestion` (Guacamole) |
| 50 | Seguridad | nodo `zona-seguridad` · ns `wazuh`, `soc` |
| 60 | Desarrollo | nodos `zona-desarrollo` y `zona-runners` · ns `desarrollo`, `runners`, `pruebas` |
| 70 | Backup | nodo `zona-backup` · ns `backup` (rest-server) |
| 80 | Puestos de trabajo | portátiles y PC (agente de Wazuh con EDR) |
| 90 | Invitados | solo Internet |
| 99 | Equipos de red e impresoras | syslog a Wazuh, escaneo con OpenVAS |

Si los nodos del clúster están en VLAN distintas, cada nodo va en la VLAN de su zona.
Si todo el clúster está en una sola VLAN, la separación entre zonas la hace solo Calico.

## Reglas (todo lo demás, bloqueado)

| # | Interfaz | Origen | Destino | Puerto | Para qué |
|---|---|---|---|---|---|
| 1 | WAN | any | VIP pública → NAT a nodos DMZ :30443/:30080 | 443, 80 | Acceso público, solo a BunkerWeb |
| 2 | WAN | any | OPNsense | 1194/UDP o 51820/UDP | VPN de administradores |
| 3 | VPN | admins | nodo gestión (Guacamole) | 443 | Acceso al bastión |
| 4 | GESTIÓN | Guacamole | servidores, red | 22, 3389 | Administración (nadie más tiene SSH/RDP) |
| 5 | GESTIÓN | Guacamole | OPNsense, BunkerWeb | 443 | Consolas de administración |
| 6 | todas | any interna | nodos seguridad :31514, :31515 | 1514, 1515 | Agentes de Wazuh externos |
| 7 | RED, DMZ | equipos, OPNsense | nodos seguridad :30514 | 514/UDP | Syslog a Wazuh |
| 8 | SEGURIDAD | Shuffle (IP nodo) | OPNsense API | 443 | Bloquear IP atacante |
| 9 | PUESTOS | any | VIP pública / DMZ | 443 | Uso de aplicaciones, SSO y GitLab |
| 10 | DESARROLLO | runners | Internet | 80, 443 | Dependencias, base de datos de Trivy |
| 11 | BACKUP | rest-server | copia fuera de la sede | 443/22 | 3.ª copia (regla 3-2-1) |
| 12 | todas | any | any | any | **BLOQUEAR + registrar** |

## Suricata

- **Interfaz WAN, modo IPS** (Inline, Netmap), con reglas ET Open y bloqueo activado.
- **Interfaces internas, modo IDS** (solo alertas), para no cortar tráfico legítimo por un falso positivo.
  En el clúster se suma el DaemonSet `sensores/suricata` (IDS en cada nodo).

## Integraciones

- **Syslog → Wazuh:** *System › Settings › Logging › Remote*, destino `<IP nodo>:514/UDP`, con todas las
  categorías del firewall y de Suricata (eve).
- **API para Shuffle:** *System › Access › Users*: usuario `shuffle` con solo el privilegio
  *Firewall: Alias: Edit*, una API key y un alias `bloqueados_soc` (tipo *Host(s)*) usado en una regla
  de bloqueo en WAN. El flujo de Shuffle añade la IP con `POST /api/firewall/alias_util/add/bloqueados_soc`.
- **Administración:** *System › Settings › Administration*: escuchar solo en la interfaz de GESTIÓN.
- **Alta disponibilidad:** *System › High Availability*: pfsync + CARP con VIP en WAN y en cada VLAN.
- **Copia de la configuración:** *System › Configuration › Backups*, cifrada; súbala al repositorio
  de Restic desde el bastión.
