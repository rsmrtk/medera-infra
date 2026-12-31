#!/usr/bin/env bash
# Initialises and configures OpenBao. Idempotent: a repeated run only updates the config,
# existing generated secrets are not overwritten.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"
mkdir -p "$STATE_DIR/bao"

bao_connect
if [ "$(curl -sS --cacert "$TMP/bao-ca.crt" https://127.0.0.1:18200/v1/sys/init | jq -r .initialized)" != "true" ]; then
  # Static seal: unsealing is automatic, init returns recovery keys and a root token
  curl -sS --fail-with-body --cacert "$TMP/bao-ca.crt" -X POST \
    -d '{"recovery_shares":1,"recovery_threshold":1}' https://127.0.0.1:18200/v1/sys/init >"$STATE_DIR/bao/init.json"
  echo "OpenBao initialised, keys are in $STATE_DIR/bao/init.json (600)"
  jq -r '"X-Vault-Token: " + .root_token' "$STATE_DIR/bao/init.json" >"$TMP/bao-hdr"
fi
for _ in $(seq 1 30); do
  [ "$(bao sys/seal-status | jq -r .sealed)" = "false" ] && break
  sleep 1
done

bao sys/mounts | jq -e '.data["secret/"]' >/dev/null ||
  bao sys/mounts/secret -X POST -d '{"type":"kv","options":{"version":"2"}}' >/dev/null
bao sys/auth | jq -e '.data["kubernetes/"]' >/dev/null ||
  bao sys/auth/kubernetes -X POST -d '{"type":"kubernetes"}' >/dev/null
# Without token_reviewer_jwt, OpenBao in a pod reviews tokens with its own ServiceAccount (auth-delegator)
bao auth/kubernetes/config -X POST -d '{"kubernetes_host":"https://kubernetes.default.svc"}' >/dev/null

# Every ESO store has its own role and ServiceAccount and reads only its own prefix:
# <role> <ServiceAccount in external-secrets> <kv prefix>
while read -r role sa prefix; do
  jq -n --arg p "$prefix" '{policy: ("path \"secret/data/" + $p + "/*\" {\n  capabilities = [\"read\"]\n}\n")}' >"$TMP/policy.json"
  bao "sys/policies/acl/eso-$prefix" -X PUT -d @"$TMP/policy.json" >/dev/null
  jq -n --arg sa "$sa" --arg p "eso-$prefix" '{
    bound_service_account_names: [$sa], bound_service_account_namespaces: ["external-secrets"],
    audience: "openbao", token_policies: [$p], token_ttl: "1h"}' >"$TMP/role.json"
  bao "auth/kubernetes/role/$role" -X POST -d @"$TMP/role.json" >/dev/null
done <<'EOF'
external-secrets external-secrets platform
eso-storage eso-storage storage
eso-medera eso-medera medera
eso-velero eso-velero velero
eso-monitoring eso-monitoring monitoring
EOF

# Root CA: the source of truth stays on the Mac (OpenBao lives and dies with the cluster), in-cluster consumers read OpenBao
jq -n --rawfile c "$CA_DIR/root.crt" --rawfile k "$CA_DIR/root.key" '{"tls.crt": $c, "tls.key": $k}' >"$TMP/ca.json"
bao_put platform/root-ca "$TMP/ca.json"

# Argo CD ops account password: generated once, then read from the Mac (simulates a password manager)
PASS_FILE="$STATE_DIR/argocd-ops.pass"
[ -s "$PASS_FILE" ] || openssl rand -base64 24 | tr -d '\n' >"$PASS_FILE"
# htpasswd produces the $2y prefix, Argo CD (Go bcrypt) expects $2a
bcrypt=$(htpasswd -niBC 10 ops <"$PASS_FILE" | cut -d: -f2 | sed "s/^.2y/\$2a/")
jq -n --rawfile p "$PASS_FILE" --arg b "$bcrypt" '{password: $p, bcrypt: $b}' >"$TMP/argo.json"
bao_put platform/argocd "$TMP/argo.json"

# Generated secrets. Values go through env, not arguments, so they are not visible in the process list.
pw() { openssl rand -base64 33 | tr -d '/+=\n' | cut -c1-32; }
gen_garage() { R=$(openssl rand -hex 32) A=$(openssl rand -base64 32) jq -n '{rpc_secret: env.R, admin_token: env.A}'; }
gen_db() {
  R=$(pw) O=$(pw) M=$(pw) C=$(pw) jq -n '{"root-password": env.R, "openmrs-password": env.O,
    "monitoring-password": env.M, "canary-password": env.C}'
}
# SSE-C: 32 bytes in base64. DB backups cannot be decrypted without this key
gen_ssec() { S=$(openssl rand -base64 32) jq -n '{"customer-key": env.S}'; }
# Without this, Velero would use the built-in static password for the Kopia repository
gen_kopia() { P=$(pw) jq -n '{"repository-password": env.P}'; }
# The OpenMRS password policy requires upper and lower case letters and a digit: the suffix guarantees them
gen_app() { P="$(pw)Aa1" jq -n '{"admin-password": env.P}'; }
bao_ensure storage/garage gen_garage
bao_ensure medera/db gen_db
bao_ensure medera/backup-ssec gen_ssec
bao_ensure velero/kopia gen_kopia
bao_ensure medera/app gen_app
gen_grafana() { P=$(pw) jq -n '{"admin-user": "admin", "admin-password": env.P}'; }
bao_ensure monitoring/grafana gen_grafana
# An empty token means Telegram is not configured; `make telegram` stores the real values
gen_telegram() { jq -n '{"bot-token": "", "chat-id": "0"}'; }
bao_ensure monitoring/telegram gen_telegram
bao_ensure platform/telegram gen_telegram

echo "OpenBao configured: kv-v2, kubernetes auth, ESO roles (platform, storage, medera, velero, monitoring), secrets"
