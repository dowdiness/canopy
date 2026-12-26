#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
LOOMARK_ROOT="$PROJECT_ROOT/apps/loomark"
CLI="$PROJECT_ROOT/_build/native/release/build/dowdiness/loomark_cli/main/main.exe"
WARREN_BIN_DIR="$PROJECT_ROOT/_build/tools/bin"

if [ "${CANOPY_SKIP_LOOMARK_BUILD:-0}" != "1" ]; then
  if [ ! -x "$WARREN_BIN_DIR/warren" ]; then
    "$PROJECT_ROOT/scripts/install-local-warren.sh" "$WARREN_BIN_DIR"
  fi
  (
    cd "$LOOMARK_ROOT"
    npm ci
    npm run build:server
    npm run build:styles
    rm -rf dist
    "$WARREN_BIN_DIR/warren" build --public-dir "$LOOMARK_ROOT/public"
  )
  (
    cd "$PROJECT_ROOT"
    NEW_MOON_MOD=0 moon build --release --target native apps/loomark-cli/main
  )
else
  npm ci --prefix "$LOOMARK_ROOT"
fi

test -s "$LOOMARK_ROOT/dist/index.html"
test -s "$PROJECT_ROOT/_build/js/release/build/dowdiness/loomark/server/api/api.js"
test -s "$CLI"
# A downloaded CI artifact has lost this permission.
chmod +x "$CLI"

cd "$LOOMARK_ROOT/examples/vanilla"
npm ci

if [ "${CANOPY_SKIP_LOOMARK_CHECKS:-0}" != "1" ]; then
  "$SCRIPT_DIR/check-loomark-e2e.sh" sync
fi

PLAYWRIGHT_HTML_OPEN=never node ./node_modules/playwright/cli.js \
  test --config=playwright.sync.config.ts "$@"
