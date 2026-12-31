#!/usr/bin/env bash
# Runs the DB restore test from the same CronJob as the weekly run and shows its output.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
K="kubectl --context $CTX -n medera"
job="restore-test-manual-$(date +%s)"
$K create job "$job" --from=cronjob/restore-test >/dev/null
$K wait --for=jsonpath='{.status.phase}'=Running pod -l "job-name=$job" --timeout=300s >/dev/null
$K logs -f "job/$job"
$K wait --for=condition=Complete "job/$job" --timeout=60s >/dev/null
