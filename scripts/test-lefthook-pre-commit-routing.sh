#!/usr/bin/env bash
# The pre-commit hook must run its one job whatever is staged. Lefthook skips
# jobs or fails for some of these cases when the job is filtered by files.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
lefthook="$(realpath "$(command -v "${LEFTHOOK_BIN:-lefthook}")")"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT

mkdir "$fixture/bin" "$fixture/repo"
export CALLS="$fixture/calls"
printf '#!/bin/sh\necho "$*" >>"$CALLS"\n' >"$fixture/bin/just"
chmod +x "$fixture/bin/just"
export PATH="$fixture/bin:$PATH"

cd "$fixture/repo"
cp "$root/lefthook.yml" .
echo baseline >deleted.mbt
echo baseline >renamed.mbt
git init --quiet
git config user.email lefthook-routing@example.invalid
git config user.name lefthook-routing-test
git add .
git commit --quiet -m baseline

check() {
  : >"$CALLS"
  "$lefthook" run pre-commit >"$fixture/output" 2>&1 || { cat "$fixture/output" >&2; echo "FAIL $1" >&2; exit 1; }
  [ "$(cat "$CALLS")" = hook-moonbit-prepare ] || { echo "FAIL $1: called '$(cat "$CALLS")'" >&2; exit 1; }
  echo "PASS $1"
  git reset --hard --quiet 2>/dev/null
}

echo text >notes.txt && git add notes.txt
check 'unrelated text'
git rm --quiet deleted.mbt
check 'deleted source'
git mv renamed.mbt moved.txt
check 'renamed source'
git -c core.hooksPath=/dev/null clone --quiet . deps/linked
git add deps/linked 2>/dev/null
check 'gitlink'
