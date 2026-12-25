#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${1:-$SCRIPT_DIR/..}" && pwd)"
LOOMARK_ROOT="$PROJECT_ROOT/apps/loomark"
WARREN="$PROJECT_ROOT/_build/tools/bin/warren"
SIDEBAR_DIST="$LOOMARK_ROOT/dist-sidebar"

"$SCRIPT_DIR/build-loomark-standalone.sh" "$PROJECT_ROOT"

rm -rf "$SIDEBAR_DIST"
(
  cd "$LOOMARK_ROOT"
  "$WARREN" build \
    --browser-entry examples/sidebar_fixture \
    --server-entry "" \
    --dist "$SIDEBAR_DIST"
  npm run build:server
)
(
  cd "$PROJECT_ROOT"
  NEW_MOON_MOD=0 moon build --release --target native apps/loomark-cli/main
)
