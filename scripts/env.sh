#!/usr/bin/env bash
# Environment for all scripts: ENV=staging|prod, values come from the medera-envs repository next to this one.
# shellcheck disable=SC2034 # variables are used by the scripts that source this file
case "${ENV:-}" in staging | prod) ;; *) echo "set ENV=staging or ENV=prod" >&2; exit 2 ;; esac
WORKSPACE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENVS_DIR="${ENVS_DIR:-$WORKSPACE/medera-envs}"
APP_DIR="${APP_DIR:-$WORKSPACE/medera}"
WORKFLOW_DIR="${WORKFLOW_DIR:-$WORKSPACE/medera-workflow}"
# shellcheck source=/dev/null
. "$ENVS_DIR/$ENV/env.sh"
CTX="$CLUSTER" # cluster-up.sh writes this context without the k3d- prefix
STATE_DIR="$HOME/.config/medera/$ENV"
CA_DIR="$HOME/.config/medera/ca"

# render <file>: prints the template with environment values filled in (@DOMAIN@ and others)
render() {
  sed -e "s|@DOMAIN@|$DOMAIN|g" -e "s|@BRANCH@|$BRANCH|g" -e "s|@ENV@|$ENV|g" -e "s|@TITLE@|$TITLE|g" \
    -e "s|@CLUSTER@|$CLUSTER|g" -e "s|@API_PORT@|$API_PORT|g" -e "s|@HTTP_PORT@|$HTTP_PORT|g" -e "s|@HTTPS_PORT@|$HTTPS_PORT|g" "$1"
}

# The CA may have been created under another name, so the name is read from the certificate
ca_cn() { openssl x509 -in "$CA_DIR/root.crt" -noout -subject -nameopt multiline | sed -n 's/^ *commonName *= //p'; }
