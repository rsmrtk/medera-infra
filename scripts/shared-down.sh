#!/usr/bin/env bash
# Stops what both environments share: the edge proxy and the dnsmasq started by dns-up.sh (by its pid file).
set -euo pipefail
docker rm -f medera-edge >/dev/null 2>&1 && echo "edge proxy removed" || true
PIDFILE="${HOME}/.local/state/medera/dnsmasq.pid"
if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
  kill "$(cat "$PIDFILE")"
  echo "dnsmasq stopped"
fi
rm -f "$PIDFILE"
