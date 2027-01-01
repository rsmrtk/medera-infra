#!/usr/bin/env bash
# The DB disappears while the backend starts. OpenMRS gives up for good, so the startup probe must stop the container,
# and the backend must become Ready without help once the DB is back. Downtime is about 5 min.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"
SEL=app.kubernetes.io/name=medera-backend
unblock() { $K -n medera delete ciliumnetworkpolicy test-db-loss --ignore-not-found >/dev/null; }
trap 'unblock; _cleanup' EXIT
wait_for() { # wait_for <seconds> <what> <command...>
  local t=$1 what=$2 s; shift 2; s=$(date +%s)
  until "$@"; do [ $(( $(date +%s) - s )) -lt "$t" ] || { echo "FAIL: no $what in ${t}s"; exit 1; }; sleep 2; done
  echo "$(date -u +%H:%M:%S) $what"
}
old=$($K -n medera get pod -l $SEL -o name)
$K -n medera rollout restart deploy/backend >/dev/null
new_pod() { pod=$($K -n medera get pod -l $SEL -o name); [ -n "$pod" ] && [ "$pod" != "$old" ]; }
logged() { grep -q "$1" <<<"$($K -n medera logs "$pod" -c backend 2>/dev/null)"; }
restarted() { [ "$($K -n medera get "$pod" -o jsonpath='{.status.containerStatuses[0].restartCount}')" -gt 0 ]; }
wait_for 120 "new backend pod" new_pod
wait_for 180 "OpenMRS is starting" logged 'Starting up OpenMRS'
$K apply -f - >/dev/null <<'YAML'
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata: { name: test-db-loss, namespace: medera }
spec:
  endpointSelector: { matchLabels: { app.kubernetes.io/name: medera-backend } }
  egressDeny:
    - toEndpoints: [{ matchLabels: { app.kubernetes.io/name: mariadb } }]
YAML
echo "$(date -u +%H:%M:%S) failure: the backend cannot reach the DB"
wait_for 600 "container stopped by the startup probe" restarted
unblock
echo "$(date -u +%H:%M:%S) the DB is reachable again"
$K -n medera rollout status deploy/backend --timeout=10m >/dev/null
echo "$(date -u +%H:%M:%S) OK: the backend recovered by itself"
