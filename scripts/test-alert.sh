#!/usr/bin/env bash
# An artificial failure (backend scaled to 0) must fire the page alert MederaAvailabilityBudgetBurnFast
# in Alertmanager. The backend is restored afterwards. The application is unavailable for ~10-15 min.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"
ALERT=MederaAvailabilityBudgetBurnFast
restore() { $K -n medera scale deploy/backend --replicas=1 >/dev/null; }
trap 'restore; _cleanup' EXIT
port_forward monitoring svc/kube-prometheus-stack-alertmanager 19093 9093
sleep 3
active() { curl -sf "http://127.0.0.1:19093/api/v2/alerts?active=true&filter=alertname%3D%22$ALERT%22" | jq 'length'; }

# The alert may remain from earlier downtime (backend rollout): wait until the 5m window clears
w=$(date +%s)
until [ "$(active)" = 0 ]; do
  [ $(( $(date +%s) - w )) -lt 1200 ] || { echo "FAIL: $ALERT was active before the failure and has not cleared in 20 min"; exit 1; }
  sleep 15
done
start=$(date +%s)
$K -n medera scale deploy/backend --replicas=0 >/dev/null
echo "$(date -u +%H:%M:%S) failure: backend scaled to 0"
until [ "$(active)" -gt 0 ]; do
  [ $(( $(date +%s) - start )) -lt 1200 ] || { echo "FAIL: the alert did not fire within 20 min"; exit 1; }
  sleep 15
done
fired=$(( $(date +%s) - start ))
curl -sf "http://127.0.0.1:19093/api/v2/alerts?active=true&filter=alertname%3D%22$ALERT%22" \
  | jq -r '.[0] | "alert: \(.labels.alertname) severity=\(.labels.severity) receivers=\([.receivers[].name]|join(",")) runbook=\(.annotations.runbook_url)"'
echo "$(date -u +%H:%M:%S) alert is active in Alertmanager ${fired}s after the failure"
restore
$K -n medera rollout status deploy/backend --timeout=30m >/dev/null
echo "$(date -u +%H:%M:%S) backend is Ready again $(( $(date +%s) - start ))s after the failure started"
echo "OK: the alert fired on an artificial failure"
