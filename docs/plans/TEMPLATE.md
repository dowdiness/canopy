# Plan Template

Use this template for any non-trivial task that should be executable by a coding
agent across sessions.

Keep one plan file per task. Link the plan from the canonical GitHub issue and
link the issue from the plan — the links are reciprocal and required in both
directions. When implementation completes, delete or archive the plan in the
same change and record the outcome in the issue. See
[Completing a plan](#completing-a-plan) below. Superseded or abandoned plans
also leave `docs/plans/`.

```md
# <Task Title>

**Status:** Draft

## GitHub Issue

Canonical issue: <https://github.com/dowdiness/canopy/issues/N>

The issue and this plan MUST link each other (reciprocal link): the issue
points to this plan, and this plan points back to the issue above. A shared
queue issue is not closed when this plan completes unless the whole issue is
done.

## Why

Brief problem statement. State the current pain clearly and concretely.

## Scope

In:
- `path/to/file_a`
- `path/to/file_b`

Out:
- unrelated subsystem x
- optional follow-up y

## Current State

- Link the exact code/docs that define today's behavior.
- Note known constraints or invariants.

## Desired State

- Describe the end state in observable terms.
- Prefer outcomes over implementation preferences.

## Steps

1. First change.
2. Second change.
3. Validation / cleanup.

## Acceptance Criteria

- [ ] Concrete observable behavior or invariant.
- [ ] Required call sites migrated.
- [ ] Docs updated if public behavior or workflow changed.
- [ ] On completion, current requirements preserved, incoming links updated,
      and this plan deleted or archived.

## Validation

```bash
moon check
moon test
```

Add any submodule- or frontend-specific commands that are required for this
task.

## Risks

- Migration risk, performance risk, or known ambiguity.

## Notes

- Optional implementation notes.
- Link related GitHub issues, PRs, or archived plans.
```

## Completing a plan

- Archive to `docs/archive/` when the plan contains useful rationale,
  alternatives, validation evidence, or historical context. Prefer archiving
  when uncertain whether that information will be needed.
- Delete when the plan has no remaining value beyond information already
  preserved in current documentation, the issue, or the PR. Git history retains
  the old file; deletion must not discard the only record of a current contract.
- Before either action, move any still-applicable requirements or operational
  guidance to their canonical documents and update incoming repository links.
  Update issue/PR links to point to the archive, current guidance, or a
  historical commit permalink instead of a removed branch path.
- Archived plans must clearly state their terminal status and outcome. Record
  completion in the issue even when the plan is deleted. A completed plan must
  not remain in `docs/plans/` merely because its checklist is marked done.
- For partially completed work, retain the plan only while it still owns
  unfinished scope. Clearly distinguish the completed and remaining work; do not
  discard the remaining scope.
