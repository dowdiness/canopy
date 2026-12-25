#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
LOOMARK_ROOT="$PROJECT_ROOT/apps/loomark"
SIDEBAR_DIST="$LOOMARK_ROOT/dist-sidebar"

if [ "${CANOPY_SKIP_LOOMARK_BUILD:-0}" != "1" ]; then
  "$SCRIPT_DIR/build-loomark-e2e.sh" "$PROJECT_ROOT"
fi

test -s "$LOOMARK_ROOT/dist/index.html"
test -s "$SIDEBAR_DIST/index.html"

cd "$LOOMARK_ROOT/examples/vanilla"
if [ ! -d node_modules ]; then
  npm ci
fi

if [ "${CANOPY_SKIP_LOOMARK_BUILD:-0}" != "1" ]; then
  npm run typecheck
fi

PLAYWRIGHT_HTML_OPEN=never npm test -- "$@"

# Exercise the copied Sidebar's mobile branch in an isolated test entry.
# Its output is separate from the production dist checked above.
LOOMARK_STANDALONE_DIST="$SIDEBAR_DIST" \
  LOOMARK_PLAYWRIGHT_CONFIG=playwright.sidebar.config.ts \
  PLAYWRIGHT_HTML_OPEN=never npm test
