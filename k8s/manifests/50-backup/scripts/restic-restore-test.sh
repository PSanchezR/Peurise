#!/bin/sh
# Prueba de restauración: recupera la última copia y comprueba que el volcado no está vacío.
set -u
U="$(cat /secrets/rest_user)"; P="$(cat /secrets/rest_pass)"
export RESTIC_REPOSITORY="rest:http://${U}:${P}@rest-server.backup.svc.cluster.local:8000/${U}/${REPO_NAME}"
export RESTIC_PASSWORD_FILE=/secrets/repo_password
export RESTIC_CACHE_DIR=/tmp/restic-cache
restic restore latest --target /restore || { echo "RESTORE_TEST=FAIL repo=${REPO_NAME}"; exit 1; }
if find /restore -type f -size +0 | grep -q .; then
  echo "RESTORE_TEST=OK repo=${REPO_NAME} ficheros=$(find /restore -type f | wc -l)"
else
  echo "RESTORE_TEST=FAIL repo=${REPO_NAME} motivo=vacio"; exit 1
fi
