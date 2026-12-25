#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
VANILLA_ROOT="$PROJECT_ROOT/apps/loomark/examples/vanilla"
QUINT_TOOLS="$PROJECT_ROOT/tools/verification/sync_session"
SCOPE="${1:-all}"

case "$SCOPE" in
  standalone)
    (
      cd "$VANILLA_ROOT"
      npm run typecheck
    )
    ;;
  sync)
    if [ ! -x "$QUINT_TOOLS/node_modules/.bin/quint" ]; then
      npm ci --prefix "$QUINT_TOOLS" --ignore-scripts --no-audit --no-fund
    fi
    (
      cd "$VANILLA_ROOT"
      npm run test:model:check
      npm run test:model:oracle
      npx tsc --noEmit -p tsconfig.sync.json
    )
    ;;
  all)
    "$0" standalone
    "$0" sync
    ;;
  *)
    echo "usage: $0 [standalone|sync|all]" >&2
    exit 1
    ;;
esac
