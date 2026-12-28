#!/usr/bin/env bash
# Fail when docs/plans holds a finished plan: delete it or move it to docs/archive/.
set -euo pipefail
cd "${1:-$(dirname "$0")/..}"

if grep -rnaiE --include='*.md' \
  '^[[:blank:]]*(([-*+]|[0-9]+[.)])[[:blank:]]+)?(\*\*)?Status(\*\*)?:(\*\*)?[[:blank:]]*(Executed|Implemented|Completed?|Done|Shipped|Superseded|Abandoned|Cancell?ed|Product framing superseded)\b' \
  docs/plans; then
  echo "error: finished plans in docs/plans (listed above)" >&2
  exit 1
fi
