#!/usr/bin/env bash
# Platform check: OpenBao is unsealed, ESO syncs, Argo CD is in sync with Git, login works only as ops.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
K="kubectl --context $CTX"
URL=https://medera.argocd.$DOMAIN
PASS_FILE="$STATE_DIR/argocd-ops.pass"

sealed=$($K -n openbao exec openbao-0 -- bao status -format=json | jq -r .sealed)
echo "OpenBao sealed=$sealed"; [ "$sealed" = false ]

$K wait --for=condition=Ready clustersecretstore/openbao --timeout=60s
$K -n cert-manager wait --for=condition=Ready externalsecret/root-ca --timeout=60s
$K -n argocd wait --for=condition=Ready externalsecret/argocd-ops-account --timeout=60s

for app in root policies; do
  st=$($K -n argocd get application "$app" -o jsonpath='{.status.sync.status}/{.status.health.status}/{.status.sync.revision}')
  echo "Argo $app: $st"; [[ "$st" == Synced/Healthy/* ]]
done
$K get validatingpolicy workload-hardening -o jsonpath='{.metadata.name}: ready={.status.conditionStatus.ready}{"\n"}'

code=$(curl -s -o /dev/null -w '%{http_code}' "$URL/")
echo "$URL/ -> $code"; [ "$code" = 200 ]

# admin is disabled: a session for admin must be rejected
code=$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"x"}' "$URL/api/v1/session")
echo "admin login -> $code (expected 401)"; [ "$code" = 401 ]

# ops: the password goes from a file through stdin, never into the chat or process arguments
code=$(jq -n --rawfile p "$PASS_FILE" '{username: "ops", password: $p}' |
  curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d @- "$URL/api/v1/session")
echo "ops login -> $code (expected 200)"; [ "$code" = 200 ]
echo "OK: the platform works"
