#!/usr/bin/env bash
# Kyverno lets only CI-signed images from the mirror into namespaces with images.medera.io/verify=true.
# Checked through admission in server dry-run mode: no pods are created.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
K="kubectl --context $CTX"
NS=supply-chain-test
REG=ghcr.io/rsmrtk/medera
trap '$K delete namespace $NS --ignore-not-found --wait=false >/dev/null' EXIT
$K apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Namespace
metadata:
  name: $NS
  labels: { images.medera.io/verify: "true", pod-security.kubernetes.io/enforce: restricted }
YAML

pod() { # name image
  cat <<YAML
apiVersion: v1
kind: Pod
metadata: { name: $1, namespace: $NS }
spec:
  automountServiceAccountToken: false
  securityContext: { runAsNonRoot: true, runAsUser: 65534, seccompProfile: { type: RuntimeDefault } }
  containers:
    - name: c
      image: $2
      command: ["sleep", "60"]
      securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: { drop: [ALL] } }
      resources: { requests: { cpu: 10m, memory: 16Mi }, limits: { memory: 32Mi } }
YAML
}
fail=0
check() { # description image expectation(allow|rejection text)
  local out rc=0
  out=$(pod t "$2" | $K apply --dry-run=server -f - 2>&1) || rc=$?
  if [ "$3" = allow ]; then
    if [ $rc = 0 ]; then echo "OK    $1: accepted"; else echo "FAIL  $1: rejected: $out"; fail=1; fi
  elif [ $rc != 0 ] && grep -q "$3" <<<"$out"; then echo "OK    $1: rejected ($3)"
  else echo "FAIL  $1: expected rejection '$3', got rc=$rc: $out"; fail=1; fi
}
check "image straight from Docker Hub" "docker.io/library/busybox:1.37@sha256:5b0da975d434fb4475a57a353c505122dffbe8b066b7414a3a4391e20bc41028" "only images from ghcr.io/rsmrtk/medera/ are allowed"
check "unsigned image in our registry" "$REG/policy-test-unsigned:1.37@sha256:5b0da975d434fb4475a57a353c505122dffbe8b066b7414a3a4391e20bc41028" "is not signed"
check "CI-signed image from the mirror" "$REG/alpine-k8s:1.35.12@sha256:557fa9e0d361fb4cc79188fbce28c0dfcdbc94de7d01e2634f263d20ce5850ab" allow
[ $fail = 0 ] && echo "OK: the supply chain is verified at admission" || exit 1
