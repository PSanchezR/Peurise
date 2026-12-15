# total_sec · Arquitectura de seguridad corporativa open source

| Fichero | Qué es |
|---|---|
| `Arquitectura de seguridad corporativa open source.pdf` | Documento de referencia: 12 herramientas en 4 capas |
| `k8s/` | Implementación en Kubernetes: manifiestos y script `deploy.sh` |
| `k8s/README.md` | Guía técnica del despliegue |
| `Despliegue Kubernetes - Arquitectura de seguridad.pdf` | Documento explicativo con diagramas y pasos |

Inicio rápido:

```bash
cd k8s
./deploy.sh ayuda
./deploy.sh up          # clúster kind + fases 0..6 (unos 14 GB de RAM)
```

La historia de commits sigue el orden en que se construyó cada parte; `git log --reverse` la cuenta paso a paso.
