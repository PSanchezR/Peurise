#!/bin/sh
# Copia /backup al repositorio <usuario>/<REPO_NAME> del rest-server (append-only).
# Imprime RESTIC_RESULT=OK|FAIL para que Wazuh vigile que las copias terminan bien.
set -u
U="$(cat /secrets/rest_user)"; P="$(cat /secrets/rest_pass)"
export RESTIC_REPOSITORY="rest:http://${U}:${P}@rest-server.backup.svc.cluster.local:8000/${U}/${REPO_NAME}"
export RESTIC_PASSWORD_FILE=/secrets/repo_password
export RESTIC_CACHE_DIR=/tmp/restic-cache
fail() { echo "RESTIC_RESULT=FAIL repo=${REPO_NAME} paso=$1"; exit 1; }
restic cat config >/dev/null 2>&1 || restic init || fail init
restic backup --host "${REPO_NAME}" --tag k8s /backup || fail backup
restic check --read-data-subset=5% || fail check
restic snapshots --latest 1 --compact
echo "RESTIC_RESULT=OK repo=${REPO_NAME}"
