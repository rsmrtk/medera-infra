#!/usr/bin/env bash
# Admission check: a correct pod passes, every single violation is rejected.
# The namespace uses PSA baseline, so the rejection comes from Kyverno, not from PSA.
# Only --dry-run=server: the request passes the Kyverno webhooks, but nothing is created in the cluster.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
K="kubectl --context $CTX"
NS=policy-test
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMG='nginxinc/nginx-unprivileged:1.29-alpine@sha256:0c79d56aee561a1d81c63f00eee5fb5fe29279560cdc55e91425133104c7fbe6'

$K apply -f "$ROOT/tests/policy/namespace.yaml" >/dev/null

good=$(jq -n --arg img "$IMG" '{
  apiVersion: "v1", kind: "Pod", metadata: {name: "policy-probe"},
  spec: {
    automountServiceAccountToken: false,
    securityContext: {runAsNonRoot: true, runAsUser: 101, seccompProfile: {type: "RuntimeDefault"}},
    containers: [{
      name: "c", image: $img,
      securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: ["ALL"]}},
      resources: {requests: {cpu: "10m", memory: "16Mi"}, limits: {memory: "64Mi"}}
    }]
  }}')

fail=0
# $1 description, $2 jq filter that breaks the pod, $3 expectation: allow|deny, $4 expected message fragment
probe() {
  local out rc
  out=$(jq "$2" <<<"$good" | $K -n "$NS" apply --dry-run=server -f - 2>&1) && rc=0 || rc=$?
  if [ "$3" = allow ] && [ $rc -eq 0 ]; then
    echo "OK    $1: accepted"
  elif [ "$3" = deny ] && [ $rc -ne 0 ] && grep -q "workload-hardening" <<<"$out" && grep -q "$4" <<<"$out"; then
    echo "OK    $1: rejected by Kyverno ($4)"
  else
    echo "FAIL  $1: rc=$rc, expected $3"; echo "$out" | head -3; fail=1
  fi
}

probe "correct pod" '.' allow ""
probe "latest tag without digest" '.spec.containers[0].image="nginx:latest"' deny "digest"
probe "no limits.memory" 'del(.spec.containers[0].resources.limits)' deny "limits.memory"
probe "runAsNonRoot: false" '.spec.securityContext.runAsNonRoot=false | .spec.securityContext.runAsUser=0' deny "runAsNonRoot"
probe "no readOnlyRootFilesystem" 'del(.spec.containers[0].securityContext.readOnlyRootFilesystem)' deny "readOnlyRootFilesystem"
probe "no drop ALL" 'del(.spec.containers[0].securityContext.capabilities)' deny "drop"
probe "Deployment with a bare tag (autogen)" '{apiVersion: "apps/v1", kind: "Deployment", metadata: {name: "policy-probe"},
  spec: {selector: {matchLabels: {app: "p"}}, template: {metadata: {labels: {app: "p"}}, spec: (.spec | .containers[0].image="nginx:1.29")}}}' deny "digest"

# The PITR job pod must get a writable /tmp, otherwise mariadb-binlog silently cuts large events
mounts=$(jq '.metadata.labels = {"batch.kubernetes.io/job-name": "probe-pitr"} | .spec.containers[0].name = "mariadb"' <<<"$good" \
  | $K -n "$NS" apply --dry-run=server -o json -f - \
  | jq -c '[(.spec.volumes[]? | select(.name == "tmp" and .emptyDir != null) | .name), (.spec.containers[0].volumeMounts[]? | select(.mountPath == "/tmp") | .name)]')
if [ "$mounts" = '["tmp","tmp"]' ]; then
  echo "OK    PITR restore pod: /tmp added by Kyverno"
else
  echo "FAIL  PITR restore pod: no writable /tmp ($mounts)"; fail=1
fi

if [ $fail -ne 0 ]; then echo "FAIL: some results differ from the expected ones"; exit 1; fi
echo "OK: admission policies work"
