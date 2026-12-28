#!/usr/bin/env bash
# Fail on any error, and on any warning located in a file outside deps/.
# Usage: check-strict.sh [moon-check-args...]
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"

# --deny-warn would stop at the first dependency that warns and leave the
# packages that import it unchecked.
status=0
output="$(moon check "$@" 2>&1)" || status=$?
echo "$output"
[ "$status" -eq 0 ] || exit "$status"

if grep -F "$root/" <<<"$output" | grep -vF "$root/deps/"; then
  echo "error: warnings outside deps/ (listed above)" >&2
  exit 1
fi
