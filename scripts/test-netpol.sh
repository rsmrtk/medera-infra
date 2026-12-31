#!/usr/bin/env bash
# Proves that the CNI enforces NetworkPolicy: access works -> default deny -> no access -> explicit allow -> access works.
# Creates and removes only its own namespace netpol-test.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
K="kubectl --context $CTX -n netpol-test"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

cleanup() { kubectl --context "$CTX" delete namespace netpol-test --ignore-not-found --wait=false >/dev/null; }
trap cleanup EXIT

# A previous run may have left the namespace in Terminating
kubectl --context "$CTX" wait --for=delete namespace/netpol-test --timeout=120s 2>/dev/null || true

kubectl --context "$CTX" apply -f "$ROOT/tests/netpol/base.yaml" >/dev/null
$K wait --for=condition=Ready pod/server pod/client --timeout=180s >/dev/null

probe() { $K exec client -- wget -q -T 3 -O /dev/null http://server:8080/ 2>/dev/null && echo open || echo blocked; }

expect() {
  local want=$1 got
  got=$(probe)
  echo "$2: $got (expected $want)"
  [ "$got" = "$want" ]
}

expect open "no policies"
$K apply -f "$ROOT/tests/netpol/deny-all.yaml" >/dev/null
sleep 3
expect blocked "default deny ingress+egress"
$K apply -f "$ROOT/tests/netpol/allow-client-egress.yaml" >/dev/null
sleep 3
expect blocked "client egress allowed, server ingress still denied"
$K apply -f "$ROOT/tests/netpol/allow-server-ingress.yaml" >/dev/null
sleep 3
expect open "explicit allow on both sides"
echo "OK: NetworkPolicy is enforced"
