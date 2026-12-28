#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
IDEAL_ROOT="$REPO_ROOT/apps/ideal"
WEB_ROOT="$IDEAL_ROOT/web"

echo "=== Building Canopy Ideal Editor ==="

"$REPO_ROOT/scripts/moon-toolchain.sh"
export PATH="$HOME/.moon/bin:$PATH"

# 1. Init submodules
echo "→ Submodules..."
cd "$REPO_ROOT"
git submodule update --init --recursive

# This script is also usable outside the GitHub Actions setup boundary.
# Bootstrap the global registry once before the first MoonBit build.
echo "→ MoonBit registry..."
"$REPO_ROOT/scripts/moon-update.sh"

# 2. Moon build (release JS)
# apps/ideal is a moon.work member, so workspace mode skips the JS
# bundle vite expects. See #335.
cd "$IDEAL_ROOT"
echo "→ MoonBit build (release JS)..."
moon build --target js --release

# 3. Vite build
echo "→ Vite build..."
cd "$WEB_ROOT"
npm ci --ignore-scripts 2>/dev/null || npm install
npm run build

echo "=== Build complete: $WEB_ROOT/dist/ ==="

# 4. Deploy (if --deploy flag passed)
if [[ "${1:-}" == "--deploy" ]]; then
  echo "→ Deploying to Cloudflare Pages..."
  npx wrangler pages deploy dist --project-name canopy
  echo "=== Deployed ==="
fi
