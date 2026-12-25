#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
LOOMARK_ROOT="$PROJECT_ROOT/apps/loomark"
QUINT_TOOLS="$PROJECT_ROOT/tools/verification/sync_session"

if [ "${CANOPY_SKIP_LOOMARK_BUILD:-0}" != "1" ]; then
  "$SCRIPT_DIR/build-loomark-e2e.sh" "$PROJECT_ROOT"
fi

test -s "$LOOMARK_ROOT/dist/index.html"
test -s "$PROJECT_ROOT/_build/js/release/build/dowdiness/loomark/server/api/api.js"

cd "$LOOMARK_ROOT/examples/vanilla"
if [ ! -d node_modules ]; then
  npm ci
fi

if [ "${CANOPY_SKIP_LOOMARK_BUILD:-0}" != "1" ]; then
  if [ ! -x "$QUINT_TOOLS/node_modules/.bin/quint" ]; then
    npm ci --prefix "$QUINT_TOOLS" --ignore-scripts --no-audit --no-fund
  fi
  npm run test:model:check
  npm run test:model:oracle
  npx tsc --noEmit -p tsconfig.sync.json
fi

PLAYWRIGHT_HTML_OPEN=never node ./node_modules/playwright/cli.js \
  test --config=playwright.sync.config.ts "$@"
