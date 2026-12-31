#!/usr/bin/env bash
# Runs the DB restore test from the same CronJob as the weekly run and shows its output.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
K="kubectl --context $CTX -n medera"
# Two runs at once would share the scratch instance and break each other
active=$($K get jobs -o json | jq -r '.items[] | select((.metadata.name | startswith("restore-test")) and (.status.active // 0) > 0) | .metadata.name')
[ -z "$active" ] || { echo "FAIL: a restore test is already running: $active"; exit 1; }
job="restore-test-manual-$(date +%s)"
$K create job "$job" --from=cronjob/restore-test >/dev/null
# wait fails at once if the pod does not exist yet
$K wait --for=create pod -l "job-name=$job" --timeout=60s >/dev/null
$K wait --for=jsonpath='{.status.phase}'=Running pod -l "job-name=$job" --timeout=300s >/dev/null
$K logs -f "job/$job"
$K wait --for=condition=Complete "job/$job" --timeout=60s >/dev/null
