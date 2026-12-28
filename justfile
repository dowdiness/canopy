set shell := ["nu", "-c"]

moon_update := justfile_directory() + "/scripts/moon-update.sh"

# Show this help message
help:
    @just --list

# Verify CLAUDE.md is a symlink to AGENTS.md
check-agent-doc-links:
    @bash ./scripts/check-agent-doc-links.sh

# Run tests for the root MoonBit workspace
test:
    @moon test --release

# Fail on unformatted code, stale interfaces, errors, and warnings
check: check-agent-doc-links fmt
    @git diff --exit-code --ignore-submodules
    @moon check --deny-warn

# Format Canopy's packages and regenerate their interfaces
fmt:
    @./scripts/format.sh

# Build main module (default target)
build:
    @moon build --release

# Build JavaScript artifacts for canopy + graphviz
build-js:
    @./scripts/build-js.sh

# Build web application (MoonBit + Waku)
build-web:
    @./scripts/build-web.sh

# Run Waku web Playwright E2E tests
test-web-e2e:
    @./scripts/test-web-e2e.sh

# Run canvas Playwright E2E tests
test-canvas-e2e:
    @./scripts/test-canvas-e2e.sh

# Run demo-react Playwright E2E tests
test-demo-react-e2e:
    @./scripts/test-demo-react-e2e.sh

# Run realistic ideal editor response benchmarks
benchmark-ideal-editor-response:
    @cd apps/ideal/web; npm run test:perf

# Build tree-sitter-moonbit for ast-grep custom-language support
setup-ast-grep:
    @./scripts/setup-ast-grep-moonbit.sh

# Build JS artifacts and start the Waku web dev server
web-dev: build-js
    @cd apps/web; npm run dev

# Clean build artifacts
clean:
    @moon clean
    @rm -rf target _build
    @rm -rf apps/web/dist release

# Install the pre-push hook, and refuse pushes that need unpushed submodule commits
install-hooks:
    @lefthook install
    @git config push.recurseSubmodules check

# Run all CI checks locally
ci: check test

# Refresh MoonBit registry dependencies explicitly for local development
registry-refresh:
    @bash "{{ moon_update }}"

# Run benchmarks
bench:
    @moon bench --release
    @cd deps/event-graph-walker; moon bench --release

# Package release artifacts (version is positional)
release-artifacts version:
    @test -n "{{ version }}"
    @./scripts/package-release.sh "{{ version }}"
