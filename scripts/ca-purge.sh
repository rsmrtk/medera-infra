#!/usr/bin/env bash
# Removes the shared CA: trust in the keychain and the CA files. Affects both environments.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"
[ -f "$CA_DIR/root.crt" ] || { echo "no CA to remove"; exit 0; }
CN=$(ca_cn)

while security find-certificate -c "$CN" "$KEYCHAIN" >/dev/null 2>&1; do
  security delete-certificate -c "$CN" "$KEYCHAIN"
done
rm -rf "$CA_DIR"
echo "CA removed"
