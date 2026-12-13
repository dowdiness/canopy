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

## Index navigation and import (independent gate)

Run `tools/verification/loomark/navigation.sh` with Bash, Node/npm, jq and
MoonBit. This uses the same Quint lockfile and needs no JVM. After changing
the model, pass `--update` to regenerate `navigation_cases_wbtest.mbt`.

`Startup.qnt` checks a remote URL separately from browser history. It varies
saved replica presence, account resolution, discovery and Back before either
response. A saved replica waits for a matching account but not discovery.
Without a saved copy, a catalog hit starts loading. Failed lookup or discovery
is not evidence of absence; only a mismatch or confirmed absence replaces the
URL. Mutations check these distinctions and cancellation despite late replies.
This gate stops at selection; it does not generate MoonBit cases.

`Navigation.qnt` separates app commands from a browser list and cursor. Its
closure test grows the state set from index and direct startup, then checks
every enabled transition for safety **and** membership in that set. Insufficient
expansion fails the check. The mutation test requires the same safety predicate
to reject an extra push after failure for card, sidebar and New (M48), revealing
the mounted fallback after index deletion (M49), and keeping the pending intent
after a missing URL, both immediately and on late completion (M50).

`DirectA` starts where cold startup has confirmed the account and found A.
The replay drives storage, account and discovery through the app to reach
that state. `Recheck` is one logical step in Quint. The replay expands it
into visibility and account messages, checks stale GETs on either side of
confirmation, and requires one fresh GET for an interrupted read and none
for an explicit retry prompt. `OtherAccount` and `Tombstone` end the link
with a history replacement. Mutations lose the link, retry implicitly,
open across accounts or keep a deleted URL.

Each ITF `states[]` item records `event.tag`, net app `command.tag`, resulting
`screen.tag`, `url.tag` and zero-based `cursor["#bigint"]`. `Start` opens the
index; `DirectB` starts at local B. `Loading` and `Failed` keep the index in
front for remote A. `Delete` includes the mounted local document's replacement
behind it. `Missing` normalizes the current entry to `Home` with `Replace`.
`Stay` means no app navigation, even for browser Back/Forward. `Notes` includes
the resulting URL change. Each entry remembers whether it was opened from
the index. `Notes` uses that marker, not the cursor: direct B → Notes → Back
→ Notes pushes the index twice (M51). A switch preserves the marker. Selecting
the active B stays put. Each `New` issues one Push or Replace directly to a
fresh `Draft`; the replay supplies a distinct ID per creation. Mutations also
cover replacing the active B, reusing a draft and deleting the original local
document instead of the mounted B (M53–55).

The `OnlyB` root checks a single local document. `DeleteNoId` deletes it and
fails to allocate the replacement. Back keeps the failed creation retryable
at `Home`; `RetryCreation` mounts the new draft behind the index without
navigating. Mutations ignore Back or reveal the draft on Retry.

History has at most three entries (optional direct document, index, opened
document). The model allows two creations and one outstanding remote read.
It excludes traversal to discarded drafts, deletion after New and reselection
of A after successful activation. `Delete` and `Missing` end the trace except
for outstanding completion. Playwright checks actual traversal, reload,
history delivery and HTTP requests.

`navigation.jq` keeps every named scenario and scans 256 simulations of up to
eight steps (seed `0x051`). It keeps a sample through its last new combination
of previous screen and URL, event, command, resulting screen and URL. MoonBit
replays those tuples against the root update; the cursor stays in ITF only.

`Import.qnt` checks closure separately for two distinct imports. `Begin` starts
a read, `Finish` retains the imported document and `Save` confirms durability.
Login readiness requires no outstanding reads or saves. Both completion orders
are checked: the latest completion activates unless navigation, deletion or IME
composition invalidated that request. Mutations cover restoring eligibility on
Forward after Back (M52), losing pending reads on last-document deletion (M56),
dropping completion when replacement allocation failed (M57), first completion
winning, interrupting IME and premature login. It also checks Back from a
failed card with a sidebar import pending, completion between requesting
Notes and browser traversal, and failed ordinary New preserving eligibility.

A separate check places the deletion acknowledgment before, between or after
the two import completions, in both completion orders. Active deletion prevents
pending reads from activating but still retains their documents. Unrelated
deletion leaves activation intact.
Fallback uses the newest eligible row at acknowledgment, including imports
completed before their first save. Mutations reverse either eligibility rule,
freeze fallback at confirmation, or choose an older or blocked row. Import
checks readiness rather than login itself and excludes decoding, read and
storage failures, retry recovery and liveness. It generates no MoonBit cases;
root and browser tests exercise integration.
