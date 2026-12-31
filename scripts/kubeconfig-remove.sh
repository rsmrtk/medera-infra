#!/usr/bin/env bash
# Removes the kubeconfig entries of this environment's cluster. Other entries are not touched.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
kubectl config delete-context "$CLUSTER" >/dev/null 2>&1 || true
kubectl config delete-cluster "$CLUSTER" >/dev/null 2>&1 || true
kubectl config delete-user "$CLUSTER" >/dev/null 2>&1 || true
