#!/usr/bin/env bash
# copy-password.sh <namespace> <secret>: copies the admin password to the clipboard without printing it.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
kubectl --context "$CTX" -n "$1" get secret "$2" -o jsonpath='{.data.admin-password}' | base64 -d | pbcopy
echo "$TITLE: password is in the clipboard, login: admin"
