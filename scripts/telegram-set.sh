#!/usr/bin/env bash
# Stores the Telegram bot token and chat id in OpenBao (monitoring/telegram, platform/telegram) and subscribes Argo CD.
# The token is read without echo, so it reaches neither shell history nor process arguments. ESO updates Alertmanager within 5 min.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"
[ "$ENV" = prod ] || { echo "staging alerts do not page anyone by design; see them in Alertmanager and Grafana"; exit 1; }
read -rsp "Bot token (from @BotFather): " token; echo
read -rp "Chat id (a number, negative for a group): " chat
[[ "$chat" =~ ^-?[0-9]+$ ]] || { echo "chat id must be a number"; exit 1; }
bao_connect
T="$token" C="$chat" jq -n '{"bot-token": env.T, "chat-id": env.C}' >"$TMP/tg.json"
bao_put monitoring/telegram "$TMP/tg.json"
bao_put platform/telegram "$TMP/tg.json"
# Argo CD: failed sync and Degraded for all applications, successful sync only for the product
for p in medera platform; do
  $K -n argocd annotate appproject "$p" --overwrite \
    "notifications.argoproj.io/subscribe.on-sync-failed.telegram=$chat" \
    "notifications.argoproj.io/subscribe.on-health-degraded.telegram=$chat" >/dev/null
done
$K -n argocd annotate application medera-prod --overwrite "notifications.argoproj.io/subscribe.on-sync-succeeded.telegram=$chat" >/dev/null
$K -n argocd annotate externalsecret argocd-notifications-secret force-sync="$(date +%s)" --overwrite >/dev/null
$K -n monitoring annotate externalsecret alertmanager-medera force-sync="$(date +%s)" --overwrite >/dev/null
echo "Telegram is configured; to verify, a test alert arrives after make test-alert ENV=prod"
