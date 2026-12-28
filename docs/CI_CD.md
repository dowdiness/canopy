# CI / CD

How continuous integration and deployment are wired up for Canopy. The
`.github/workflows/*.yml` files are the source of truth; this document
summarises them.

## Workflows

There are five workflow files in `.github/workflows/`:

| File | Triggers | Purpose |
|------|----------|---------|
| `ci.yml` | push to `main`, pull requests, manual dispatch | All gating checks |
| `benchmark.yml` | pull requests | Benchmark comparison with the base branch |
| `deploy-cloudflare.yml` | push to `main`, manual dispatch | Deploy the example apps to Cloudflare |
| `release.yml` | release tags, manual dispatch | Build versioned release artifacts |
| `copilot-setup-steps.yml` | (assistant tooling) | Environment setup steps used by remote agents |

### `ci.yml`

The main gating workflow. Job names match the file:

`canvas-e2e` has a dedicated `run_canvas_e2e` path filter because the canvas
runtime depends on `modules/canvas-graph`. A module-only canvas-graph change
therefore runs the Canvas browser suite without enabling unrelated web, Ideal,
or demo E2E jobs. The aggregation gate accepts a skipped Canvas job only when
that filter is false. The exact path membership is maintained in the `changes`
job of `.github/workflows/ci.yml`; this document describes the contract rather
than duplicating its globs.

| Job | What it runs |
|-----|--------------|
| `repo-checks` | Dependency rules (`./scripts/check-deps.sh`; its header lists them), `./scripts/check-workspace-versions.py`, `node ./scripts/check-export-manifest.mjs`. When their inputs change, also validation of the tooling configuration and the release contract tests |
| `test-main` | `./scripts/check-agent-doc-links.sh`, `./scripts/check-documentation-lifecycle.sh`, `moon check --deny-warn`, a diff check after `./scripts/format.sh`, `moon test --release`, `moon build --release` |
| `test-workspaces` | Matrix over the directories with their own `moon.work`: `deps/event-graph-walker`, `deps/loom`, `apps/canvas`. Each runs `moon check --deny-warn` and `moon test --release` |
| `prove` | `moon prove` in `modules/semantic/proof` after installing Why3 1.7.2 + Z3 via opam (cached) |
| `benchmark` | PR only: selected Canopy package benchmarks on the PR and base branches, plus the editor-response performance gate when affected |
| `build-js` | setup-moonbit registry bootstrap, `./scripts/build-js.sh`; uploads the generated JS/d.ts/mbti artifacts listed below |
| `web-build` | Default Waku build plus TypeScript/boundary checks for `apps/web`, then the ProseMirror typecheck |
| `waku-build` | Builds the production Worker from downloaded MoonBit artifacts, verifies bundle/type boundaries, runs preview/production Wrangler dry-runs and startup analysis, and uploads the release artifacts |
| `waku-e2e` | Canonical route, lifecycle, compatibility, and production-preview Playwright suites for `apps/web` |
| `waku-workerd` | Built Worker and same-origin Signaling smoke under local workerd |
| `ideal-web-e2e` | Playwright suite for `apps/ideal/web` |
| `demo-react-e2e` | Playwright suite for `examples/demo-react` |
| `canvas-e2e` | Playwright suite for `apps/canvas/web`; selected by the `run_canvas_e2e` output from the `changes` job |
| `all-checks-passed` | Aggregation gate; fails unless every required job succeeds or is an accepted path-filtered skip |

The local `setup-moonbit` composite action owns MoonBit registry bootstrap for
CI. Its registry cache is keyed by a schema version, runner platform, exact
MoonBit toolchain/core pair, `moon.work`, and every workspace `moon.mod`. An exact cache hit performs no registry refresh; a cold or
partial restore invokes the bounded-retry wrapper once, and the resulting state
is saved under the exact key. Build, test, benchmark, proof, release, and deploy
operations in prepared CI environments do not refresh the registry themselves.
The self-contained Cloudflare Workers Builds scripts bootstrap once after their
own toolchain/submodule setup, and `just registry-refresh` remains the explicit
local refresh entry point.

#### Uploaded artifacts (`build-js`)

`actions/upload-artifact@v7` uploads the following paths under the name
`moonbit-js-build`:

```
_build/js/release/build/dowdiness/canopy/ffi/lambda/lambda.js
_build/js/release/build/dowdiness/canopy/ffi/lambda/lambda.d.ts
_build/js/release/build/dowdiness/canopy/ffi/lambda/moonbit.d.ts
_build/js/release/build/dowdiness/canopy/ffi/json/json.js
_build/js/release/build/dowdiness/canopy/ffi/json/json.d.ts
_build/js/release/build/dowdiness/canopy/ffi/json/moonbit.d.ts
_build/js/release/build/dowdiness/canopy/ffi/markdown/markdown.js
_build/js/release/build/dowdiness/canopy/ffi/markdown/markdown.d.ts
_build/js/release/build/dowdiness/canopy/ffi/markdown/moonbit.d.ts
_build/js/release/build/dowdiness/graphviz/browser/browser.js
_build/js/release/build/dowdiness/graphviz/browser/browser.d.ts
```

Retention: default for the workflow (7 days at time of writing — check
`ci.yml` for the live value).

### `benchmark.yml`

Runs on pull requests. Measures selected Canopy packages against the base
branch; the comparison gate checks that both runs completed, not whether the
numbers regressed. The PR comment contains the completion status and a link to
the workflow run's `benchmark-comparison` artifact. That artifact retains the
full comparison and raw output for 30 days. The editor-response performance
gate separately enforces its response-time budget.

### `deploy-cloudflare.yml`

Deploys on every push to `main` (and on manual dispatch). The matrix has six
entries — five Cloudflare Pages projects and one Cloudflare Workers deployment:

| Matrix name | Cloudflare project | Type | Source directory |
|-------------|--------------------|------|------------------|
| `ideal` | `canopy-ideal` | Pages | `apps/ideal/web/dist` |
| `prosemirror` | `canopy-prosemirror` | Pages | `examples/prosemirror/dist` |
| `demo-react` | `canopy-demo-react` | Pages | `examples/demo-react/dist` |
| `block-editor` | `canopy-block-editor` | Pages | `apps/block-editor/web/dist` |
| `canvas` | `canopy-canvas` | Pages | `apps/canvas/web/dist` |
| `relay-server` | `canopy-relay` | Workers | `apps/relay-server` |

Requires the secrets `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID`.

`apps/web` is intentionally absent from this workflow. Cloudflare Workers
Builds connects directly to GitHub and deploys `apps/web` to the
`canopy-examples` Worker after every push to `main`; its build and deploy
settings are documented in
[`apps/web/CLOUDFLARE_DEPLOYMENT.md`](../apps/web/CLOUDFLARE_DEPLOYMENT.md).

> Earlier revisions of this doc described deployment via GitHub Pages to
> `dowdiness.github.io/crdt/`. That path is no longer used.

### `release.yml`

Packages release artifacts using `./scripts/package-release.sh`. Currently
covers **native** and **JavaScript**; WebAssembly is not part of the release
workflow.

The release checkout uses full history (`fetch-depth: 0`) so the changelog
 generator can inspect tags reachable from the explicit `SOURCE_SHA`. It
accepts only strict stable Canopy tags (`vMAJOR.MINOR.PATCH` without leading
zeroes), peels annotated tags, excludes the current version, and selects the
nearest previous reachable tag by commit history. A shallow repository fails
rather than producing incomplete notes. If no previous tag is reachable, the
generator falls back to the latest 10 commits through `SOURCE_SHA`.

The generated `CHANGELOG.txt` is the sole release-note source: the GitHub
Release action uses `body_path` and does not request auto-generated release
notes. Releases with a previous tag link to its compare range; first releases
link to the version's commits page.

## Running locally

Common entry points (just recipes that wrap `scripts/`):

`just` is the canonical command runner and owns the repository recipes.

```sh
just help                  # List all recipes
just test                  # Tests for the root workspace
just check                 # moon check, format, regenerate interfaces, moon check --deny-warn
just fmt                   # moon fmt and moon info on Canopy's own packages
just build                 # moon build --release
just build-js              # Build the FFI JS artifacts CI uploads
just build-web             # build-js + default Waku build in apps/web
just test-web-e2e          # canonical Waku and production-preview Playwright suites
just test-demo-react-e2e   # Playwright suite for examples/demo-react
just test-canvas-e2e       # Playwright suite for apps/canvas/web
just bench                 # moon bench --release (root + event-graph-walker)
just ci                    # check + test
just web-dev               # build-js then start the apps/web Waku dev server
just install-hooks         # Install the Git hooks
just registry-refresh      # explicitly refresh the local MoonBit registry
just release-artifacts v0.2.0 # Package release artifacts (positional version)
```

### Opening a pull request

After the targeted edit loop and independent review are complete, commit and
push the candidate normally. The pre-push hook checks it, and GitHub CI validates the exact pull-request commit:

```sh
git fetch origin main
git push
```

Any commit, amend, rebase, cherry-pick, submodule-pointer, manifest, or generated
interface change requires another normal push. Fetch `origin/main` immediately
before opening, updating, or merging the PR; if it moved, sync the branch and
push again. The local gate is a feedback optimization, not durable evidence.
Workspace builds, complete suites, JavaScript artifact builds, and browser E2E
remain GitHub CI work, and `All Checks Passed` remains the merge authority.

## Pre-push hook

`just install-hooks` installs the hook described by `lefthook.yml` and sets
`push.recurseSubmodules=check` for the clone. A push then:

- is refused by Git when it needs a submodule commit that is on no remote of
  that submodule;
- runs `just check` on the root workspace and formats `apps/canvas`;
- runs the documentation check when `docs/` changed, and the `apps/web` type and
  boundary checks when `apps/web` changed.

`just check` writes formatting and interface changes to the working tree and
then fails if anything is uncommitted; commit the result and push again. It runs
no tests. Tests, builds and browser E2E are GitHub CI work.

## Adding new gating checks

Add the job to `ci.yml`, then add its name to the `needs:` list and status
predicate under `all-checks-passed`. For path-filtered jobs such as
`canvas-e2e`, the aggregate accepts `success`, or `skipped` only when
the corresponding filter output is exactly `false`;
unexpected skips fail the aggregate. A missing entry there silently lets
failures through.

## Troubleshooting

- **`build-js` fails because artifacts are missing.** `scripts/build-js.sh`
  verifies the eleven JS/d.ts/mbti paths listed above. The most common cause is
  running it without `submodules: recursive` checked out, because graphviz is a
  submodule.
- **`prove` fails to find Why3 or Z3.** The cache key includes the OS and
  arch; cache misses re-install via opam. If versions ever change, bump the
  cache key in `ci.yml`.
- **`test-main` fails at "Check formatting".** Run `just fmt` locally and commit the result.
- **The hook does not run.** Run `just install-hooks`. If Lefthook reports a
  custom `core.hooksPath`, unset it as the message describes and run it again.
- **Submodule checkouts.** Every checkout step uses `submodules: recursive`.
  If you add a new workflow, copy that setting.

## References

- [GitHub Actions Documentation](https://docs.github.com/en/actions)
- [MoonBit CLI Reference](https://docs.moonbitlang.com)
- [Workflow files](../.github/workflows/) — authoritative
- [Active backlog](https://github.com/dowdiness/canopy/issues)
