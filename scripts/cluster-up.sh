#!/usr/bin/env bash
# Creates the k3d cluster and installs Cilium. Idempotent: an existing cluster is not recreated.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"

CILIUM_VERSION=1.20.6
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if ! k3d cluster list -o json | jq -e --arg n "$CLUSTER" '.[] | select(.name == $n)' >/dev/null; then
  cfg=$(mktemp -d); trap 'rm -rf "$cfg"' EXIT
  render "$ROOT/cluster/k3d.yaml" >"$cfg/k3d.yaml"
  k3d cluster create --config "$cfg/k3d.yaml"
fi

# Kubeconfig entry named after the cluster (k3d would call it k3d-<name>). The current context is not switched
kubeconfig="$HOME/.kube/config"
work=$(mktemp -d)
"$ROOT/scripts/kubeconfig-remove.sh"
k3d kubeconfig get "$CLUSTER" | sed -E "s/(k3d|admin@k3d)-$CLUSTER/$CLUSTER/g" >"$work/new"
KUBECONFIG="$kubeconfig:$work/new" kubectl config view --flatten --raw >"$work/merged"
chmod 600 "$work/merged"
cp "$work/merged" "$kubeconfig"
rm -rf "$work"

# Cilium needs a shared bpffs mount on every node; k3d nodes are containers, so mount it inside them
for node in $(docker ps --filter "label=k3d.cluster=${CLUSTER}" --format '{{.Names}}' | grep -E -- '-(server|agent)-'); do
  if ! docker exec "$node" sh -c 'mount | grep -q "/sys/fs/bpf type bpf"'; then
    docker exec "$node" mount bpffs /sys/fs/bpf -t bpf
  fi
  docker exec "$node" mount --make-shared /sys/fs/bpf
done

helm upgrade --install cilium cilium \
  --repo https://helm.cilium.io --version "$CILIUM_VERSION" \
  --kube-context "$CTX" --namespace kube-system \
  --values "$ROOT/cluster/cilium-values.yaml" --wait --timeout 10m

# After an OrbStack restart k3d nodes get new IPs while Cilium keeps the old ones in CiliumNode:
# tunnels lead nowhere and pods on different nodes cannot reach each other. Restarting the agents fixes it.
stale=0
for node in $(docker ps --filter "label=k3d.cluster=${CLUSTER}" --format '{{.Names}}' | grep -E -- '-(server|agent)-'); do
  ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$node")
  known=$(kubectl --context "$CTX" get ciliumnode "${node#k3d-}" -o jsonpath='{.spec.addresses[?(@.type=="InternalIP")].ip}' 2>/dev/null || true)
  [ -z "$known" ] || [ "$known" = "$ip" ] || stale=1
done
if [ "$stale" = 1 ]; then
  echo "Cilium has stale node IPs: restarting the agents"
  kubectl --context "$CTX" -n kube-system rollout restart ds/cilium
  kubectl --context "$CTX" -n kube-system rollout status ds/cilium --timeout=300s
fi

kubectl --context "$CTX" wait --for=condition=Ready nodes --all --timeout=300s
kubectl --context "$CTX" get nodes -L topology.kubernetes.io/zone
