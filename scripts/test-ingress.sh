#!/usr/bin/env bash
# Test pod behind the Gateway at https://test.$DOMAIN: DNS through dnsmasq, TLS verified by macOS system trust.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
K="kubectl --context $CTX"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOST=test.$DOMAIN

render "$ROOT/tests/ingress/smoke.yaml" | $K apply -f - >/dev/null
$K -n smoke rollout status deploy/echo --timeout=180s >/dev/null

echo "DNS: $(dscacheutil -q host -a name "$HOST" | awk '/ip_address/{print $2}')"

# curl without --cacert and without -k: passes only if the root is trusted in the keychain
code=""
for _ in $(seq 1 20); do
  code=$(curl -sS -o /dev/null -w '%{http_code}' "https://${HOST}/" || true)
  [ "$code" = "200" ] && break
  sleep 3
done
echo "https://${HOST}/ -> ${code}"
[ "$code" = "200" ]

redirect=$(curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' "http://${HOST}/")
echo "http://${HOST}/ -> ${redirect}"
[ "${redirect%% *}" = "301" ]

echo "Certificate:"
# s_client (LibreSSL) returns a non-zero code after stdin closes even when the handshake succeeds
pem=$(openssl s_client -connect 127.0.0.1:443 -servername "$HOST" </dev/null 2>/dev/null || true)
printf '%s\n' "$pem" | openssl x509 -noout -issuer -enddate -text | grep -E "issuer=|notAfter|DNS:"
[[ "$(openssl x509 -noout -issuer <<<"$pem")" == *"$(ca_cn)"* ]]
echo "OK: ingress, TLS and redirect work"
