# Use Lefthook as the local validation orchestrator

## Decision

`lefthook.yml` defines what runs before a push. Its MoonBit job runs
`just check` on the whole root workspace; it does not work out which packages a
push affects. Git's `push.recurseSubmodules=check` guards submodule commits.

## Background

[ADR 0001](0001-place-validation-at-lifecycle-gates.md) defines the validation
gates; this decision defines how the local one is run.

Until 2026-12-28 a Nushell adapter mapped changed paths to packages and checked
and tested only those. That was removed because:

- checking the whole workspace is affordable: `just check` took 45 to 75 seconds
  on a heavily loaded machine;
- it checked the changed packages but not the packages that import them;
- the adapter, its submodule counterpart and their tests came to about 1,700
  lines.

## Rejected approaches and non-goals

- Selecting affected packages, a phase graph, or a validation cache.
- Running tests before a push. A repeated full run took about 45 seconds and a
  first run about five minutes; failures are found in CI instead.

## Impact

A push that breaks a test is caught by CI, not locally. Git's submodule check
accepts a commit on any remote of the submodule; CI's recursive checkout fails
when the configured URL does not have it. The setting is per clone and is
applied by `just install-hooks`.

## Implementation references

[Lefthook](../../lefthook.yml), the [Justfile](../../justfile) and
[`scripts/format.sh`](../../scripts/format.sh).
