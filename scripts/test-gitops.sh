#!/usr/bin/env bash
# A change in Git reaches the cluster through Argo CD and is rolled back with git revert.
# Test change: frontend HPA maxReplicas 4 -> 5 (safe, pods are not restarted), as a patch in medera-envs/<env>/medera.
# The script pushes two commits (change and revert) to the environment branch; only Argo CD changes the cluster.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"
cd "$ENVS_DIR"
F=$ENV/medera/kustomization.yaml
APP=medera-$ENV
[ "$(git branch --show-current)" = "$BRANCH" ] || { echo "FAIL: medera-envs must be on branch $BRANCH"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "FAIL: the medera-envs working tree is not clean"; exit 1; }
git pull -q --ff-only origin "$BRANCH"

hpa_max() { $K -n medera get hpa frontend -o jsonpath='{.spec.maxReplicas}'; }
sync() { # sync <sha>: staging syncs itself after a refresh, prod needs an explicit operation
  local t; t=$(date +%s)
  until [ "$($K -n argocd get application "$APP" -o jsonpath='{.status.sync.revision}')" = "$1" ]; do
    $K -n argocd annotate application "$APP" argocd.argoproj.io/refresh=hard --overwrite >/dev/null
    [ $(( $(date +%s) - t )) -lt 300 ] || { echo "FAIL: Argo CD does not see $1"; exit 1; }
    sleep 5
  done
  [ "$ENV" = staging ] || $K -n argocd patch application "$APP" --type merge \
    -p "{\"operation\":{\"initiatedBy\":{\"username\":\"test-gitops\"},\"sync\":{\"revision\":\"$1\"}}}" >/dev/null
  until [ "$($K -n argocd get application "$APP" -o jsonpath='{.status.operationState.syncResult.revision}/{.status.operationState.phase}')" = "$1/Succeeded" ]; do
    [ $(( $(date +%s) - t )) -lt 600 ] || { echo "FAIL: sync of $1 did not finish in 10 min"; exit 1; }
    sleep 3
  done
}

before=$(hpa_max)
[ "$before" = 4 ] || { echo "FAIL: expected maxReplicas=4, the cluster has $before"; exit 1; }
cat >>"$F" <<'YAML'
  - target: { kind: HorizontalPodAutoscaler, name: frontend }
    patch: |
      - { op: replace, path: /spec/maxReplicas, value: 5 }
YAML
git commit -qam "test-gitops: frontend maxReplicas 5 (delivery check)"
git push -q origin "$BRANCH"
change=$(git rev-parse HEAD)
t0=$(date +%s)
sync "$change"
[ "$(hpa_max)" = 5 ] || { echo "FAIL: the change did not reach the cluster"; exit 1; }
echo "OK    change ${change:0:7} delivered by Argo CD in $(( $(date +%s) - t0 ))s: maxReplicas=$(hpa_max)"

git revert --no-edit HEAD >/dev/null
git push -q origin "$BRANCH"
revert=$(git rev-parse HEAD)
t0=$(date +%s)
sync "$revert"
[ "$(hpa_max)" = 4 ] || { echo "FAIL: rollback did not happen (maxReplicas $(hpa_max))"; exit 1; }
echo "OK    revert ${revert:0:7} delivered in $(( $(date +%s) - t0 ))s: maxReplicas=$(hpa_max)"
echo "OK: delivery and rollback through Git work"
