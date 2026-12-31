#!/usr/bin/env bash
# Platform: cert-manager, OpenBao + ESO, Garage, Envoy Gateway, Kyverno, MariaDB operator, Argo CD, monitoring, Velero.
# The order matters: root-ca for the ingress certificate comes from OpenBao through ESO.
# The script installs the operators with Helm (bootstrap); Argo CD manages everything on top of them from Git.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
K="kubectl --context $CTX"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SEAL_KEY="$STATE_DIR/bao/seal.key"
HELM="helm upgrade --install --kube-context $CTX"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

# An environment is built only from its own branch: prod from master, staging from staging
have=$(git -C "$ROOT" branch --show-current)
[ "$have" = "$BRANCH" ] || { echo "FAIL: medera-infra is on branch '$have', $ENV needs '$BRANCH'"; exit 1; }

# P is a copy of platform/ with environment values filled in
P="$TMP/platform"
cp -R "$ROOT/platform" "$P"
while IFS= read -r f; do render "$f" >"$TMP/rendered" && cp "$TMP/rendered" "$f"; done < <(grep -rlE '@[A-Z_]+@' "$P")

$HELM cert-manager oci://quay.io/jetstack/charts/cert-manager --version v1.22.0 \
  --namespace cert-manager --create-namespace \
  --values "$P/cert-manager/values.yaml" --wait --timeout 10m
$K apply -f "$P/namespaces.yaml"
$K apply -f "$P/cert-manager/internal-ca.yaml"
$K wait --for=condition=Ready clusterissuer/cluster-internal-ca --timeout=120s

# OpenBao. The static seal key is created once on the Mac (simulates a KMS) and passed as a Secret
(umask 077; mkdir -p "$(dirname "$SEAL_KEY")"; [ -s "$SEAL_KEY" ] || openssl rand -out "$SEAL_KEY" 32)
$K -n openbao create secret generic openbao-seal --from-file=key="$SEAL_KEY" \
  --dry-run=client -o yaml | $K apply -f - >/dev/null
$K apply -f "$P/openbao/tls.yaml"
$K -n openbao wait --for=condition=Ready certificate/openbao-tls --timeout=120s
# No --wait: the pod is not Ready until OpenBao is initialised
$HELM openbao oci://ghcr.io/openbao/charts/openbao --version 0.30.9 \
  --namespace openbao --values "$P/openbao/values.yaml"
until $K -n openbao get pod openbao-0 >/dev/null 2>&1; do sleep 2; done
$K -n openbao wait --for=jsonpath='{.status.phase}'=Running pod/openbao-0 --timeout=300s
"$ROOT/scripts/bao-bootstrap.sh"
$K -n openbao wait --for=condition=Ready pod/openbao-0 --timeout=120s

$HELM external-secrets external-secrets --repo https://charts.external-secrets.io --version 3.0.0 \
  --namespace external-secrets --values "$P/external-secrets/values.yaml" --wait --timeout 10m
$K apply -f "$P/external-secrets/store.yaml"
$K wait --for=condition=Ready clustersecretstore --all --timeout=120s

# Garage: S3 for backups. Secrets come from OpenBao, then layout, buckets and keys through the admin API
$K apply -f "$P/garage/garage.yaml"
until $K -n garage get pod garage-0 >/dev/null 2>&1; do sleep 2; done
# /health returns 503 until the first layout, so Ready is possible only after the bootstrap
$K -n garage wait --for=jsonpath='{.status.phase}'=Running pod/garage-0 --timeout=300s
"$ROOT/scripts/garage-bootstrap.sh"
$K -n garage wait --for=condition=Ready pod/garage-0 --timeout=120s

$K apply -f "$P/cert-manager/root-ca-externalsecret.yaml"
$K -n cert-manager wait --for=condition=Ready externalsecret/root-ca --timeout=120s
$K apply -f "$P/cert-manager/issuer.yaml"

$HELM eg oci://docker.io/envoyproxy/gateway-helm --version 1.10.1 \
  --namespace envoy-gateway-system --create-namespace \
  --values "$P/envoy-gateway/values.yaml" --wait --timeout 10m
$K apply -f "$P/envoy-gateway/gateway.yaml"
$K -n ingress wait --for=condition=Ready certificate/wildcard-rsmrtk-camp --timeout=120s
$K -n ingress wait --for=condition=Programmed gateway/edge --timeout=300s

$HELM kyverno kyverno --repo https://kyverno.github.io/kyverno/ --version 3.10.0 \
  --namespace kyverno --values "$P/kyverno/values.yaml" --wait --timeout 10m

$HELM mariadb-operator-crds mariadb-operator-crds --repo https://helm.mariadb.com/mariadb-operator --version 26.10.2 \
  --namespace mariadb-operator --wait --timeout 5m
$HELM mariadb-operator mariadb-operator --repo https://helm.mariadb.com/mariadb-operator --version 26.10.2 \
  --namespace mariadb-operator --values "$P/mariadb-operator/values.yaml" --wait --timeout 10m

$HELM argocd argo-cd --repo https://argoproj.github.io/argo-helm --version 10.20.14 \
  --namespace argocd --values "$P/argocd/values.yaml" --wait --timeout 10m
$K apply -f "$P/argocd/externalsecret.yaml" -f "$P/argocd/route.yaml"
$K -n argocd wait --for=condition=Ready externalsecret/argocd-ops-account --timeout=120s
# AppProjects come only from the script: applications cannot change the limits of their own project
$K apply -f "$ROOT/gitops/projects/"
$K apply -f "$ENVS_DIR/$ENV/bootstrap/root.yaml"
for app in root policies; do
  until $K -n argocd get application "$app" >/dev/null 2>&1; do sleep 3; done
  $K -n argocd wait --for=jsonpath='{.status.health.status}'=Healthy application/"$app" --timeout=300s
  $K -n argocd wait --for=jsonpath='{.status.sync.status}'=Synced application/"$app" --timeout=300s
done
# Monitoring (ADR-0013) goes before Velero, so the CRD for its ServiceMonitor exists
$K apply -f "$P/monitoring/secrets.yaml"
$K -n monitoring wait --for=condition=Ready externalsecret --all --timeout=120s
$HELM kube-prometheus-stack kube-prometheus-stack --repo https://prometheus-community.github.io/helm-charts --version 96.11.1 \
  --namespace monitoring --values "$P/monitoring/kube-prometheus-stack-values.yaml" --wait --timeout 15m
$HELM loki loki --repo https://grafana.github.io/helm-charts --version 7.8.0 \
  --namespace monitoring --values "$P/monitoring/loki-values.yaml" --wait --timeout 10m
$HELM alloy alloy --repo https://grafana.github.io/helm-charts --version 1.17.0 \
  --namespace monitoring --values "$P/monitoring/alloy-values.yaml" --wait --timeout 10m
# Blackbox verifies TLS with the same local root CA as the browser
$K -n ingress get secret wildcard-rsmrtk-camp-tls -o jsonpath='{.data.ca\.crt}' | base64 -d >"$TMP/root-ca.crt"
$K -n monitoring create configmap blackbox-root-ca --from-file=ca.crt="$TMP/root-ca.crt" --dry-run=client -o yaml | $K apply -f -
$HELM blackbox prometheus-blackbox-exporter --repo https://prometheus-community.github.io/helm-charts --version 13.0.0 \
  --namespace monitoring --values "$P/monitoring/blackbox-values.yaml" --wait --timeout 5m
# The Envoy service name contains a gateway hash: read it from the cluster instead of guessing
envoy_svc=$($K -n envoy-gateway-system get svc -l gateway.envoyproxy.io/owning-gateway-name=edge -o jsonpath='{.items[0].metadata.name}')
sed "s/ENVOY_SERVICE/$envoy_svc/" "$P/monitoring/scrape.yaml" | $K apply -f -
$K apply -f "$P/monitoring/rules.yaml" -f "$P/monitoring/route.yaml"
for d in "$P"/monitoring/dashboards/*.json; do
  n=$(basename "$d" .json)
  $K -n monitoring create configmap "dashboard-$n" --from-file="$n.json=$d" --dry-run=client -o yaml \
    | $K label --local -f - grafana_dashboard=1 -o yaml | $K apply -f -
done

# Velero: secrets (S3 and the Kopia password) must exist before it starts; the CA for TLS to Garage is passed as a value
$K apply -f "$P/velero/secrets.yaml"
$K -n velero wait --for=condition=Ready externalsecret --all --timeout=120s
garage_ca=$($K -n garage get secret garage-tls -o jsonpath='{.data.ca\.crt}')
$HELM velero velero --repo https://vmware-tanzu.github.io/helm-charts --version 12.2.6 \
  --namespace velero --values "$P/velero/values.yaml" \
  --set "configuration.backupStorageLocation[0].caCert=$garage_ca" --wait --timeout 10m
$K -n velero wait --for=jsonpath='{.status.phase}'=Available backupstoragelocation/default --timeout=120s
$K apply -f "$P/velero/schedule.yaml"

# Staging syncs itself. Prod is manual: this script starts only the very first sync
APP="medera-$ENV"
until $K -n argocd get application "$APP" >/dev/null 2>&1; do sleep 3; done
if [ "$ENV" = prod ] && [ -z "$($K -n argocd get application "$APP" -o jsonpath='{.status.operationState.phase}')" ]; then
  $K -n argocd patch application "$APP" --type merge \
    -p "{\"operation\":{\"initiatedBy\":{\"username\":\"make-up\"},\"sync\":{\"revision\":\"$BRANCH\"}}}" >/dev/null
fi
$K -n argocd wait --for=jsonpath='{.status.operationState.phase}'=Succeeded application/"$APP" --timeout=2400s
$K -n medera wait --for=condition=Ready mariadb/medera-db --timeout=900s
$K -n medera rollout status deploy/backend --timeout=40m
"$ROOT/scripts/app-seed.sh"
echo "OK: $TITLE is up at https://medera.$DOMAIN"
