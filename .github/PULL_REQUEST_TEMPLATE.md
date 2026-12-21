## Summary

<!-- 1-3 bullet points: what changed and why -->

-

## Issue linkage

<!-- Use Closes #N when this PR completes the issue; use Refs #N for partial work.
     If there is no issue, explain why. -->

Closes #

## UI and review evidence

<!-- Complete for UI or visual changes; otherwise write N/A. `.impeccable.md` is the canonical design source. -->

- [ ] Visible-label removal preserves accessible names, visible focus, and the keyboard path
- [ ] Interactive bounds, pointer feedback, and viewport reflow were checked in the rendered UI
- [ ] Any claimed Canopy rule cites its repository source; external guidance, recommendations, and preferences are labeled as such

## Reuse check

<!-- Follow docs/development/api-reuse.md. Record the decision once per logical
     change here, or link the existing implementation note instead of copying it.
     Pure docs/config changes may use N/A. -->
<!-- Include project APIs and actual MoonBit core APIs for the data shape involved
     (Map/Set/String/StringView/Bytes/Buffer/Option/Result/cmp/math/Array/Iter, etc.).
     Do not satisfy this by listing only Iter/Array unless the change is purely collection iteration. -->

Existing APIs considered:

| API | Location | Reused? | Reason if not |
|-----|----------|---------|---------------|
| | | | |

New helpers added (if any):

<!-- list any new helper names here and explain why each doesn't duplicate an existing API -->

Necessary mutation (if any):

<!-- Group uses with a shared reason; explain exceptional cases individually. -->

## Validation scope

<!-- Prefer behavior, state, and explicit readiness signals. Avoid fixed waits and brittle pixel assertions unless the exact value is an intended contract. -->

Boundary matrix / first failing regression:

<!-- List the behavior boundaries covered, or explain why no matrix applies. -->

Target packages:

<!-- List each affected MoonBit package or module, or explain why none applies. -->

Additional conditional gates:

<!-- Proof, browser E2E, or other checks not covered by the standard gate. -->

## Push and CI readiness

```bash
git fetch origin main
git push
```

- [ ] The branch contains the fetched `origin/main`, and the normal push
      completed without bypassing Lefthook's affected local checks.
- [ ] The committed `.mbti` diff against `origin/main` was reviewed for
      unintended API or trait-bound changes.
- [ ] Any changed submodule commit is pushed and reachable from its remote.
- [ ] The branch was pushed again after every commit, amend, rebase,
      cherry-pick, submodule-pointer, manifest, or generated-interface change.
- [ ] Review scope follows `docs/development/workflow.md#review-scope`;
      any required independent review is complete and findings are resolved.
- [ ] GitHub CI's `All Checks Passed` gate is green before merge.
