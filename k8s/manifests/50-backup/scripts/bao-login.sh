#!/bin/sh
# Obtiene de OpenBao las credenciales de Restic con la identidad del ServiceAccount del pod.
# Variables: BAO_ROLE (rol de auth kubernetes). Escribe en /secrets/.
set -eu
export BAO_ADDR="${BAO_ADDR:-http://openbao.secretos.svc.cluster.local:8200}"
BAO_TOKEN="$(bao write -field=token auth/kubernetes/login role="${BAO_ROLE}" \
             jwt=@/var/run/secrets/kubernetes.io/serviceaccount/token)"
export BAO_TOKEN
umask 077
bao kv get -field=repo_password secret/restic > /secrets/repo_password
bao kv get -field=rest_user     secret/restic > /secrets/rest_user
bao kv get -field=rest_pass     secret/restic > /secrets/rest_pass
printf '%s' "$BAO_TOKEN" > /secrets/bao_token
echo "bao-login: credenciales obtenidas para el rol ${BAO_ROLE}"
