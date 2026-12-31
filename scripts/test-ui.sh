#!/usr/bin/env bash
# UI test in headless Chromium (Playwright): login, synthetic patient registration, search. Screenshots in .build/ui/.
set -euo pipefail
# shellcheck source=scripts/env.sh
. "$(cd "$(dirname "$0")" && pwd)/env.sh"
OUT="$(cd "$(dirname "$0")/.." && pwd)/.build/ui-$ENV"
mkdir -p "$OUT"
cd "$APP_DIR/e2e"
[ -d node_modules/playwright ] || npm ci --ignore-scripts --no-audit --no-fund --silent
# Browser: PW_EXECUTABLE, then the one of this Playwright version, then any headless shell from the Playwright cache
if [ -z "${PW_EXECUTABLE:-}" ] && ! node -e 'const {chromium}=require("playwright");process.exit(require("fs").existsSync(chromium.executablePath())?0:1)' 2>/dev/null; then
  PW_EXECUTABLE=$(find "$HOME/Library/Caches/ms-playwright" "$HOME/.cache/ms-playwright" -type f -name chrome-headless-shell 2>/dev/null | sort | tail -1 || true)
  [ -n "$PW_EXECUTABLE" ] || npx playwright install chromium-headless-shell
  export PW_EXECUTABLE
fi
OMRS_ADMIN_PASSWORD="$(kubectl --context "$CTX" -n medera get secret medera-app -o jsonpath='{.data.admin-password}' | base64 -d)" \
  APP_URL="https://medera.$DOMAIN" OUT="$OUT" node ui.mjs
echo "screenshots: $OUT"
