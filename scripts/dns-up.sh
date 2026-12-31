#!/usr/bin/env bash
# dnsmasq as a user process on 127.0.0.1:53535: *.rsmrtk-camp.online -> 127.0.0.1. Shared by both environments.
# Port 5353 belongs to mDNS and the macOS resolver does not send unicast queries there.
# macOS uses it only for this domain through /etc/resolver/rsmrtk-camp.online (set up once, needs sudo).
set -euo pipefail
STATE="${HOME}/.local/state/medera"
mkdir -p "$STATE"

if [ -f "$STATE/dnsmasq.pid" ] && kill -0 "$(cat "$STATE/dnsmasq.pid")" 2>/dev/null; then
  echo "dnsmasq is already running (pid $(cat "$STATE/dnsmasq.pid"))"
else
  /opt/homebrew/opt/dnsmasq/sbin/dnsmasq \
    --conf-file=/dev/null --no-resolv --no-hosts \
    --listen-address=127.0.0.1 --bind-interfaces --port=53535 \
    --address=/rsmrtk-camp.online/127.0.0.1 \
    --pid-file="$STATE/dnsmasq.pid"
  echo "dnsmasq started (pid $(cat "$STATE/dnsmasq.pid"))"
fi

RESOLVER=/etc/resolver/rsmrtk-camp.online
if [ ! -f "$RESOLVER" ] || ! grep -q "port 53535" "$RESOLVER"; then
  echo "One manual step with sudo is needed once:"
  cat <<TXT
  sudo mkdir -p /etc/resolver && printf 'nameserver 127.0.0.1\nport 53535\n' | sudo tee $RESOLVER
TXT
  exit 1
fi
