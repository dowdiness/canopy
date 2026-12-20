#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
LOOMARK_ROOT="$PROJECT_ROOT/apps/loomark"
WARREN_BIN_DIR="$PROJECT_ROOT/_build/tools/bin"
QUINT_TOOLS="$PROJECT_ROOT/tools/verification/sync_session"

if [ ! -x "$WARREN_BIN_DIR/warren" ]; then
  "$PROJECT_ROOT/scripts/install-local-warren.sh" "$WARREN_BIN_DIR"
fi

if [ ! -x "$QUINT_TOOLS/node_modules/.bin/quint" ]; then
  npm ci --prefix "$QUINT_TOOLS" --ignore-scripts --no-audit --no-fund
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
  cd "$LOOMARK_ROOT/examples/vanilla"
  npm ci
  npm run test:model:check
  npm run test:model:oracle
  npx tsc --noEmit -p tsconfig.sync.json
  PLAYWRIGHT_HTML_OPEN=never node ./node_modules/playwright/cli.js \
    test --config=playwright.sync.config.ts "$@"
)
