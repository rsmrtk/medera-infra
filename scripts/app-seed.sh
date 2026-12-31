#!/usr/bin/env bash
# Synthetic demo patients (referencedemodata module) into an empty DB. There is no real data anywhere.
# Idempotent: does nothing if patients already exist. Generation happens on the next backend start.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
. "$ROOT/scripts/lib.sh"
COUNT="${DEMO_PATIENTS:-50}"
API="https://medera.$DOMAIN/openmrs/ws/rest/v1"
cfg="$TMP/curl.cfg"
printf 'user = "admin:%s"\n' "$($K -n medera get secret medera-app -o jsonpath='{.data.admin-password}' | base64 -d)" >"$cfg"
api() { curl -sS --fail-with-body -K "$cfg" -H 'Content-Type: application/json' "$@"; }

db_patients() {
  local primary; primary=$($K -n medera get mariadb medera-db -o jsonpath='{.status.currentPrimary}')
  # shellcheck disable=SC2016 # the variable expands in the container
  $K -n medera exec "$primary" -c mariadb -- sh -c 'mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" -N -B -e "SELECT COUNT(*) FROM openmrs.patient"'
}
# The demo data generator finds this type by its upstream name, so it is renamed only after the patients exist.
# To generate more patients later, set the name back to "OpenMRS ID" first.
rename_id_type() { api -X POST -d '{"name": "Medera ID"}' "$API/patientidentifiertype/05a29f94-c0ed-11e2-94be-8c13b969e334" >/dev/null; }
have=$(db_patients)
if [ "$have" != 0 ]; then rename_id_type; echo "demo data already exists"; exit 0; fi
uuid=$(api "$API/systemsetting?q=referencedemodata.createDemoPatientsOnNextStartup" | jq -r '.results[0].uuid')
api -X POST -d "{\"value\": \"$COUNT\"}" "$API/systemsetting/$uuid" >/dev/null
echo "referencedemodata: $COUNT synthetic patients on the next start, restarting backend"
$K -n medera rollout restart deploy/backend
$K -n medera rollout status deploy/backend --timeout=40m
rename_id_type
echo "patients in the DB after the start: $(db_patients)"
