#!/usr/bin/env bash
# Starts the shared SNI proxy on 127.0.0.1:80/443. Recreated on every run, so config changes always apply.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMAGE=docker.io/library/haproxy:3.2-alpine@sha256:8599e41b8a250dbec0e12c70f3a824cd3e447354aacc0083c27cfbec8cd0bcf5
# <env> <variable>: value from another environment without changing the current one
# shellcheck source=/dev/null
port() { (. "$ENVS_DIR/$1/env.sh"; echo "${!2}"); }

docker rm -f medera-edge >/dev/null 2>&1 || true
docker run -d --name medera-edge --restart unless-stopped \
  --read-only --cap-drop ALL --security-opt no-new-privileges --memory 128m \
  --add-host host.docker.internal:host-gateway \
  -p 127.0.0.1:80:8080 -p 127.0.0.1:443:8443 \
  -e STAGING_HTTP_PORT="$(port staging HTTP_PORT)" -e STAGING_HTTPS_PORT="$(port staging HTTPS_PORT)" \
  -e PROD_HTTP_PORT="$(port prod HTTP_PORT)" -e PROD_HTTPS_PORT="$(port prod HTTPS_PORT)" \
  -v "$ROOT/edge/haproxy.cfg:/usr/local/etc/haproxy/haproxy.cfg:ro" "$IMAGE" >/dev/null
sleep 2
[ "$(docker inspect -f '{{.State.Running}}' medera-edge)" = true ] || { docker logs medera-edge; exit 1; }
echo "edge proxy is running on 127.0.0.1:80 and :443"
