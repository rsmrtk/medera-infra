#!/usr/bin/env bash
# Velero + Kopia + Garage: file on a PVC -> backup -> namespace deletion -> restore -> same checksum.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
K="kubectl --context $CTX"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# full resource names: mariadb-operator also has Backup and Restore CRDs
NAME="velero-test-$(date +%s)"
trap '$K delete namespace velero-test --ignore-not-found --wait=false >/dev/null' EXIT

$K wait --for=delete namespace/velero-test --timeout=120s 2>/dev/null || true
$K apply -f "$ROOT/tests/velero/app.yaml" >/dev/null
$K -n velero-test wait --for=condition=Ready pod/writer --timeout=180s >/dev/null
before=$($K -n velero-test exec writer -- sh -c 'head -c 1048576 /dev/urandom > /data/payload && sha256sum /data/payload' | cut -d' ' -f1)
echo "before the backup: sha256 $before"

$K apply -f - >/dev/null <<YAML
apiVersion: velero.io/v1
kind: Backup
metadata: { name: $NAME, namespace: velero }
spec:
  includedNamespaces: [velero-test]
  ttl: 2h0m0s
YAML
$K -n velero wait --for=jsonpath='{.status.phase}'=Completed "backups.velero.io/$NAME" --timeout=300s >/dev/null
echo "backup $NAME: $($K -n velero get backups.velero.io "$NAME" -o jsonpath='{.status.phase}')"
$K -n velero get podvolumebackups.velero.io -l "velero.io/backup-name=$NAME" -o jsonpath='{range .items[*]}PodVolumeBackup {.spec.volume}: {.status.phase}, {.status.progress.totalBytes} bytes{"\n"}{end}'

$K delete namespace velero-test --wait=true >/dev/null
echo "namespace velero-test deleted together with its PVC"

$K apply -f - >/dev/null <<YAML
apiVersion: velero.io/v1
kind: Restore
metadata: { name: $NAME, namespace: velero }
spec:
  backupName: $NAME
YAML
$K -n velero wait --for=jsonpath='{.status.phase}'=Completed "restores.velero.io/$NAME" --timeout=300s >/dev/null
$K -n velero-test wait --for=condition=Ready pod/writer --timeout=180s >/dev/null
after=$($K -n velero-test exec writer -- sha256sum /data/payload | cut -d' ' -f1)
echo "after the restore: sha256 $after"
[ "$before" = "$after" ] || { echo "FAIL: checksums differ"; exit 1; }
echo "OK: the volume was restored from Velero unchanged"
