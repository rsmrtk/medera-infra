#!/usr/bin/env bash
# Creates the local root CA once, outside Git, and trusts it in the login keychain.
# Both environments share it. The key lives in ~/.config/medera/ca (simulates a secret manager, ADR-0003),
# so recreating a cluster does not require trusting it again.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

mkdir -p "$CA_DIR"
chmod 700 "$CA_DIR"

if [ ! -f "$CA_DIR/root.key" ]; then
  openssl ecparam -name prime256v1 -genkey -noout -out "$CA_DIR/root.key"
  chmod 600 "$CA_DIR/root.key"
  # nameConstraints: the CA can sign only *.rsmrtk-camp.online, even if the key leaks
  openssl req -x509 -new -key "$CA_DIR/root.key" -sha256 -days 3650 \
    -subj "/CN=Medera Local Root CA/O=Medera" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -addext "nameConstraints=critical,permitted;DNS:rsmrtk-camp.online,permitted;DNS:.rsmrtk-camp.online" \
    -out "$CA_DIR/root.crt"
  echo "root CA created: $CA_DIR/root.crt"
fi

if security find-certificate -c "$(ca_cn)" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "root CA is already in the keychain"
else
  echo "adding the root CA to the login keychain (macOS will ask for confirmation)"
  security add-trusted-cert -r trustRoot -p ssl -k "$KEYCHAIN" "$CA_DIR/root.crt"
fi
