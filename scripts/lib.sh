#!/usr/bin/env bash
# Shared by scripts: kubectl with a context, port-forward with cleanup, OpenBao calls.
# Secrets are never printed: the token goes as a header from a file, request bodies also come from files in a 700 temp dir.
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"
K="kubectl --context $CTX"
umask 077
TMP=$(mktemp -d)
PFS=()
_cleanup() {
  # wait returns 143 for a killed port-forward; under set -e that would become the script exit code
  for p in ${PFS[@]+"${PFS[@]}"}; do kill "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; done
  rm -rf "$TMP"
}
trap _cleanup EXIT

# port_forward <ns> <resource> <local port> <port>
port_forward() {
  $K -n "$1" port-forward "$2" "$3:$4" >/dev/null 2>&1 &
  PFS+=($!)
}

# bao_connect: port-forward to OpenBao and a header with the root token (needs init.json)
bao_connect() {
  $K -n openbao get secret openbao-tls -o jsonpath='{.data.ca\.crt}' | base64 -d >"$TMP/bao-ca.crt"
  port_forward openbao pod/openbao-0 18200 8200
  for _ in $(seq 1 30); do
    curl -s -o /dev/null --cacert "$TMP/bao-ca.crt" https://127.0.0.1:18200/v1/sys/health && break
    sleep 1
  done
  if [ -s "$STATE_DIR/bao/init.json" ]; then
    jq -r '"X-Vault-Token: " + .root_token' "$STATE_DIR/bao/init.json" >"$TMP/bao-hdr"
  fi
}

# bao <API path without /v1/> [curl arguments]
bao() {
  local p=$1; shift
  curl -sS --fail-with-body --cacert "$TMP/bao-ca.crt" -H @"$TMP/bao-hdr" "$@" "https://127.0.0.1:18200/v1/$p"
}

# bao_put <kv path> <json file with fields>: write kv-v2
bao_put() {
  jq '{data: .}' "$2" >"$TMP/put.json"
  bao "secret/data/$1" -X POST -d @"$TMP/put.json" >/dev/null
}

# bao_ensure <kv path> <command that prints json with fields>: write only if the secret does not exist yet
bao_ensure() {
  local path=$1; shift
  bao "secret/data/$path" >/dev/null 2>&1 && return 0
  "$@" >"$TMP/gen.json"
  bao_put "$path" "$TMP/gen.json"
  echo "OpenBao: created $path"
}

# bao_get <kv path> <field>: value to stdout (only to pass to another file or API, never to print)
bao_get() {
  bao "secret/data/$1" | jq -r --arg f "$2" '.data.data[$f]'
}
