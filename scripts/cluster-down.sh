#!/usr/bin/env bash
# Deletes only the cluster of the chosen environment. Other k3d and kind clusters are not touched.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"

if k3d cluster list -o json | jq -e --arg n "$CLUSTER" '.[] | select(.name == $n)' >/dev/null; then
  k3d cluster delete "$CLUSTER"
  "$(dirname "$0")/kubeconfig-remove.sh"
else
  echo "cluster ${CLUSTER} does not exist, nothing to delete"
fi
