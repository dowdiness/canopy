# Loomark production E2E

This directory contains the Playwright boundary for the Warren production
release. Production tests interact only with the visible Text editor and browser
storage; they do not expose a test-only control path in the application.

Run the complete boundary from the repository root:

```bash
./scripts/test-loomark-standalone-e2e.sh
```

The script builds the production release, rejects unexpected JavaScript or
removed Worker artifacts, type-checks the tests, and runs editor, Focus, and
sidebar correctness suites.

After building a release, run `npm run benchmark:index` here. Set
`LOOMARK_STANDALONE_DIST` to measure another build. Each JSON line gives a
transition and timings in ms: input to count mutation or focus (`dom`), then
to the second animation frame (`frame`, not presentation time), plus Chromium
script, style and layout deltas. Compare the two motion settings separately
(`-- --project=reduce` runs only reduced motion). Keep the first pass
(`round: 0`) separate. `散歩` and `walk` match the same documents. Compare
clearing directly (`from` is the query) and after keyboard navigation
(`from` is `after-arrows:<query>`) separately. After rapid typing and clearing, a separate row gives
the post-GC JS heap in bytes and DOM node count, not total browser memory.
Repeat with `-- --repeat-each=3` and alternate release order for comparisons.
The benchmark checks results, not machine-dependent time limits.

Long-document measurement runs separately and requires Node.js 24. From two
checkouts with initialized submodules and dependencies:

```bash
./scripts/build-loomark-standalone.sh /path/to/baseline
./scripts/build-loomark-standalone.sh
npm --prefix apps/loomark/examples/vanilla run benchmark:writing -- \
  --baseline /path/to/baseline/apps/loomark/dist \
  --candidate "$PWD/apps/loomark/dist"
```

The benchmark alternates baseline/candidate order in one Chromium browser at
1280 × 900. Each operation reports median, p95, maximum, and counts above the
10 ms target; timing alone does not fail the command. Incorrect input or Undo,
JavaScript errors, and incomplete measurements still fail it.

`benchmark-results/writing/` in this directory contains `measurements.json`
(raw samples, timing breakdowns, and release/environment identity) and
`summary.md`. Collected results are saved before exiting on interruption.
The separate CI benchmark job publishes both.

After that build, run the slower explicit-GC retention boundary when changing
Preview parsing, semantic ownership, or lazy subtree reuse:

```bash
npm --prefix apps/loomark/examples/vanilla run test:retention
```

The retention suite checks unchanged DOM-node identity and performs 5,000 edits
across a mounted 2,500-block document. Chromium must expose explicit garbage
collection and precise heap information; the dedicated Playwright configuration
supplies both flags.

After building a release, run the seeded `chaosbringer` fault-injection and
UI-fuzzing suite:

```bash
npm --prefix apps/loomark/examples/vanilla run test:chaos
```

The chaos suite runs deterministic seeded interactions against `/` and
`/about/index.html` with `dataSafety` and Loomark shell invariants, plus
mid-session `indexedDB`/`localStorage` wipes, 4× CPU throttling with 1-hour
clock skew, and `/api/*` 503 failure isolation.

The same script also builds the test-only `examples/sidebar_fixture` entry into
`apps/loomark/.sidebar-e2e-dist` and runs `sidebar.spec.ts`. This fixture imports
Loomark's copied Sidebar with `mobile=true` to cover child-origin keyboard events,
focus wrapping, disabled controls, Escape, and repeated close/reopen. It uses the
existing Warren/Playwright server boundary; no fixture route or code is included
in production `dist`.
