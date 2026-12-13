# Loomark remote opening

Run `tools/verification/loomark/run.sh` from the repository root. It needs Bash,
Node/npm, jq, the repository's MoonBit toolchain and Java 21 (or Nix). It uses
the Quint 0.32.0 lockfile in `../sync_session` and downloads Apalache 0.56.1
on first use. Leave port 8822 free so Quint starts the matching server.

`OpeningCore.qnt` separates the user's choice, editor, required revision,
durably retained content and adopted baseline. A retained update can be
adopted without fetching it again. Only a retried refresh has a previous
read to complete, and only a failure seen while selected can offer a retry.
`OpeningScenarios.qnt` checks the allowed event orders through ten steps with
Apalache. The model covers one live remote document, two revisions, switching
to a local document, read failures, retries and sign-out. It does not prove
liveness or model storage failures, deletion, IME or browser history.

The script reintroduces each bug in a temporary copy: dropping the preview
after the first commit and hiding retry after a failed refresh. It requires
the corresponding counterexample for each mutation and an explicit success
verdict for the unmodified model.

Quint emits the named ITF traces and 256 simulations with seed `0x032`.
`replay.jq` keeps all named cases and the first sample covering each new
combination of previous phase, event, next phase and selection intent.
`opening_replay_wbtest.mbt` checks the active editor, retained and adopted
revisions, row count, URL membership and retry availability after each step.
It recovers typed attempt handles from pure transitions, but checks the GET
and storage commands returned by the app via Rabbita's debug representation.
Choosing B may also store an editor hint, so that step checks only the GET.
The browser test in `standalone.spec.ts` checks actual requests and history.

After changing a scenario, run `tools/verification/loomark/run.sh --update`
and review the generated `apps/loomark/app/opening_cases_wbtest.mbt` diff.
Ordinary tests replay the checked-in cases without Quint or Java:

```sh
NEW_MOON_MOD=0 moon test --target js --release apps/loomark/app/opening_cases_wbtest.mbt
```
