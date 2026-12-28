#!/usr/bin/env bash
# Format Canopy's MoonBit packages and regenerate their interfaces.
# Packages are named because a bare `moon fmt` also rewrites the submodules.
set -euo pipefail
cd "$(dirname "$0")/.."

for workspace in . apps/canvas; do
  (
    cd "$workspace"
    mapfile -t packages < <(git ls-files 'moon.pkg' '**/moon.pkg' | xargs -n1 dirname)
    moon fmt "${packages[@]}"
    moon info "${packages[@]}"
  )
done
