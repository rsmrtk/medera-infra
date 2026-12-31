#!/usr/bin/env bash
# Garage layout, buckets and keys through the admin API v2; S3 keys go to OpenBao for ESO.
# Idempotent: existing buckets and keys are not recreated.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"

bao_connect
printf 'Authorization: Bearer %s\n' "$(bao_get storage/garage admin_token)" >"$TMP/garage-hdr"
port_forward garage pod/garage-0 13903 3903
for _ in $(seq 1 30); do curl -s -o /dev/null http://127.0.0.1:13903/health && break; sleep 1; done
# The admin API is reachable only through a port-forward to the pod, so http here never leaves the kubectl tunnel
garage() {
  local p=$1; shift
  curl -sS --fail-with-body -H @"$TMP/garage-hdr" -H 'Content-Type: application/json' "$@" "http://127.0.0.1:13903/v2/$p"
}

layout=$(garage GetClusterLayout)
if [ "$(jq '.roles | length' <<<"$layout")" = 0 ]; then
  node=$(garage GetClusterStatus | jq -r '.nodes[0].id')
  jq -n --arg id "$node" '{roles: [{id: $id, zone: "zone-a", capacity: 10000000000, tags: []}]}' >"$TMP/layout.json"
  garage UpdateClusterLayout -X POST -d @"$TMP/layout.json" >/dev/null
  jq -n --argjson v "$(jq '.version + 1' <<<"$layout")" '{version: $v}' >"$TMP/apply.json"
  garage ApplyClusterLayout -X POST -d @"$TMP/apply.json" >/dev/null
  echo "Garage: layout applied"
fi

# <bucket> <key name> <kv path in OpenBao>
while read -r bucket key path; do
  bid=$(garage "GetBucketInfo?globalAlias=$bucket" 2>/dev/null | jq -r .id) ||
    bid=$(garage CreateBucket -X POST -d "{\"globalAlias\":\"$bucket\"}" | jq -r .id)
  kid=$(garage ListKeys | jq -r --arg n "$key" '.[] | select(.name == $n) | .id' | head -1)
  [ -n "$kid" ] || kid=$(garage CreateKey -X POST -d "{\"name\":\"$key\"}" | jq -r .accessKeyId)
  jq -n --arg b "$bid" --arg k "$kid" '{bucketId: $b, accessKeyId: $k, permissions: {read: true, write: true, owner: false}}' >"$TMP/allow.json"
  garage AllowBucketKey -X POST -d @"$TMP/allow.json" >/dev/null
  garage "GetKeyInfo?id=$kid&showSecretKey=true" |
    jq '{"access-key-id": .accessKeyId, "secret-access-key": .secretAccessKey}' >"$TMP/key.json"
  bao_put "$path" "$TMP/key.json"
done <<'EOF'
medera-db medera-db medera/s3-backup
velero velero velero/s3
EOF
echo "Garage configured: buckets medera-db, velero; keys are in OpenBao"
