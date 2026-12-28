#!/usr/bin/env bash
# Format Canopy's MoonBit packages and regenerate their interfaces.
# With --check, fail when that leaves anything uncommitted.
set -euo pipefail
cd "$(dirname "$0")/.."
# In a linked worktree Git sets GIT_DIR for hooks, which makes every directory
# below look like the repository root.
unset GIT_DIR

# Packages are named because a bare `moon fmt` also rewrites the submodules.
format() (
  cd "$1"
  mapfile -t packages < <(git ls-files 'moon.pkg' '**/moon.pkg' | xargs -n1 dirname)
  moon fmt "${packages[@]}"
  moon info "${packages[@]}"
)

format .
format apps/canvas
# These belong to no workspace, and the root one would skip them silently.
MOON_WORK=off format modules/btree/proof
MOON_WORK=off format modules/semantic/proof

if [ "${1:-}" = --check ]; then
  changed="$(git status --porcelain -- '*.mbt' '*.mbt.md' '*.mbti' '*moon.pkg' '*moon.mod')"
  if [ -n "$changed" ]; then
    printf 'error: commit these files:\n%s\n' "$changed" >&2
    exit 1
  fi
fi
