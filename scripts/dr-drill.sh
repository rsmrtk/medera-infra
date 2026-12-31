#!/usr/bin/env bash
# DR drill with RTO and RPO measurement (ADR-0006).
#   A. Loss of the primary MariaDB pod: time to a new primary and to an application response, and lost confirmed writes.
#   B. Loss of the /openmrs/data volume together with the backend Deployment: restore from Velero, which files came back.
# The application is unavailable during the drill (A: ~1-2 min, B: backend start ~5-15 min).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"
API="https://medera.$DOMAIN/openmrs/ws/rest/v1"
N=medera
now() { date +%s; }
ts() { date -u +%H:%M:%S; }
# shellcheck disable=SC2016 # variables expand in the pod
sql() { $K -n $N exec "$1" -c mariadb -- sh -c 'mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" -N -B -e "$0"' "$2"; }
primary() { $K -n $N get mariadb medera-db -o jsonpath='{.status.currentPrimary}'; }
$K -n $N get secret medera-app -o jsonpath='{.data.admin-password}' | base64 -d | xargs -0 printf 'user = "admin:%s"\n' >"$TMP/curl.cfg"
app_ok() { [ "$(curl -s -m 10 -K "$TMP/curl.cfg" "$API/patient?q=Synthetic&v=default&limit=1" -o /dev/null -w '%{http_code}')" = 200 ]; }
wait_until() { local limit=$1; shift; local s; s=$(now); until "$@"; do [ $(( $(now) - s )) -lt "$limit" ] || return 1; sleep 2; done; }

app_ok || { echo "FAIL: the application does not respond before the drill"; exit 1; }

echo "== A. Loss of the primary MariaDB pod"
old=$(primary)
sql "$old" "CREATE TABLE IF NOT EXISTS dr_canary.drill (id BIGINT AUTO_INCREMENT PRIMARY KEY, ts TIMESTAMP(3) DEFAULT CURRENT_TIMESTAMP(3))"
# 20 confirmed writes, the last one right before the failure: what survives the failover is the RPO
for _ in $(seq 20); do sql "$old" "INSERT INTO dr_canary.drill () VALUES ()"; done
last=$(sql "$old" "SELECT MAX(id) FROM dr_canary.drill")
echo "$(ts) primary $old, last confirmed write id=$last"
t0=$(now)
$K -n $N delete pod "$old" --grace-period=0 --force >/dev/null 2>&1
echo "$(ts) pod $old deleted by force (node failure)"
wait_until 600 sh -c "[ \"\$($K -n $N get mariadb medera-db -o jsonpath='{.status.currentPrimary}')\" != '$old' ]" \
  || { echo "FAIL: no failover within 10 min"; exit 1; }
new=$(primary)
wait_until 300 sql "$new" "INSERT INTO dr_canary.drill () VALUES ()" >/dev/null || { echo "FAIL: the new primary does not accept writes"; exit 1; }
db_rto=$(( $(now) - t0 ))
echo "$(ts) new primary $new accepts writes: DB RTO ${db_rto}s"
wait_until 600 app_ok || { echo "FAIL: the application did not respond within 10 min after the failover"; exit 1; }
app_rto=$(( $(now) - t0 ))
lost=$(sql "$new" "SELECT $last - COUNT(*) FROM dr_canary.drill WHERE id <= $last")
echo "$(ts) the application responds: application RTO ${app_rto}s; confirmed writes lost: $lost"
wait_until 900 sh -c "$K -n $N wait --for=condition=Ready mariadb/medera-db --timeout=10s >/dev/null 2>&1" \
  && echo "$(ts) MariaDB is Ready again: the old pod came back as a replica"

echo "== B. Loss of the /openmrs/data volume (Velero)"
bpod=$($K -n $N get pod -l app.kubernetes.io/name=medera-backend -o jsonpath='{.items[0].metadata.name}')
$K -n $N exec "$bpod" -c backend -- sh -c 'date -u +%FT%TZ > /openmrs/data/dr-before-backup'
files_before=$($K -n $N exec "$bpod" -c backend -- sh -c 'find /openmrs/data -type f | wc -l')
B="medera-data-drill-$(now)"
$K apply -f - >/dev/null <<YAML
apiVersion: velero.io/v1
kind: Backup
metadata: { name: $B, namespace: velero }
spec:
  includedNamespaces: [$N]
  excludedResources: [secrets]
  labelSelector: { matchLabels: { app.kubernetes.io/name: medera-backend } }
  ttl: 24h0m0s
YAML
$K -n velero wait --for=jsonpath='{.status.phase}'=Completed "backups.velero.io/$B" --timeout=600s >/dev/null
backup_at=$(now)
echo "$(ts) backup $B Completed, files on the volume: $files_before"
sleep 30
$K -n $N exec "$bpod" -c backend -- sh -c 'date -u +%FT%TZ > /openmrs/data/dr-after-backup'
t0=$(now)
rpo=$(( t0 - backup_at ))
$K -n $N delete deploy backend --wait=true >/dev/null
$K -n $N delete pvc medera-data --wait=true >/dev/null
echo "$(ts) failure: Deployment backend and PVC medera-data deleted (volume lost)"
$K apply -f - >/dev/null <<YAML
apiVersion: velero.io/v1
kind: Restore
metadata: { name: $B, namespace: velero }
spec:
  backupName: $B
  includedResources: [deployments, replicasets, pods, persistentvolumeclaims, persistentvolumes]
YAML
$K -n velero wait --for=jsonpath='{.status.phase}'=Completed "restores.velero.io/$B" --timeout=900s >/dev/null
echo "$(ts) Velero restore Completed in $(( $(now) - t0 ))s"
$K -n $N rollout status deploy/backend --timeout=40m >/dev/null
wait_until 600 app_ok || { echo "FAIL: the application did not respond after the restore"; exit 1; }
vol_rto=$(( $(now) - t0 ))
bpod=$($K -n $N get pod -l app.kubernetes.io/name=medera-backend -o jsonpath='{.items[0].metadata.name}')
files_after=$($K -n $N exec "$bpod" -c backend -- sh -c 'find /openmrs/data -type f | wc -l')
has_before=$($K -n $N exec "$bpod" -c backend -- sh -c 'test -f /openmrs/data/dr-before-backup && echo yes || echo no')
has_after=$($K -n $N exec "$bpod" -c backend -- sh -c 'test -f /openmrs/data/dr-after-backup && echo yes || echo no')
echo "$(ts) the application responds: volume RTO ${vol_rto}s; files before $files_before, after $files_after"
echo "      file written before the backup came back: $has_before; written after the backup: $has_after (expected no, RPO ${rpo}s)"
[ "$has_before" = yes ] || { echo "FAIL: data from the backup did not come back"; exit 1; }

echo
echo "SUMMARY"
echo "  A. DB failover:         DB RTO ${db_rto}s, application RTO ${app_rto}s, confirmed writes lost $lost of 20"
echo "  B. /openmrs/data volume: RTO ${vol_rto}s, RPO equals the age of the last backup (${rpo}s in the drill; up to 24 h on schedule)"
