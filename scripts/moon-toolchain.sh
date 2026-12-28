#!/bin/sh
# Install the MoonBit version pinned in .moonbit-toolchain unless it is present.
set -eu

manifest="$(dirname "$0")/../.moonbit-toolchain"
version=$(sed -n 's/^compiler=//p' "$manifest")
export PATH="$HOME/.moon/bin:$PATH"

is_pinned() {
  moon version --all 2>/dev/null | grep -qF "moonc v$version "
}

is_pinned && exit 0
echo "moon-toolchain: installing MoonBit $version" >&2
installer=$(curl -fsSL https://cli.moonbitlang.com/install/unix.sh)
printf '%s\n' "$installer" | bash -s -- "$version"
is_pinned || {
  echo "moon-toolchain: the installed MoonBit is not $version" >&2
  exit 1
}
