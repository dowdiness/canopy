# Results

## Opus · 2026-12-28

Model claude-opus-5-6, low effort. [Per-case counts](results-opus.csv).
`baseline` is the original AGENTS.md. `project` adds path guidance only.

| Suite | Profile | Solved | Clean | Failed calls | Calls |
|---|---|---:|---:|---:|---:|
| Current | baseline | 9/9 | 7/9 | 2 | 18 |
| Current | project | 9/9 | 9/9 | 0 | 16 |
| Regression | baseline | 44/44 | 43/44 | 1 | 85 |
| Regression | project | 44/44 | 43/44 | 1 | 81 |

- An earlier current run recreated the NEW_MOON_MOD=0 hook used in Claude Code.
  It blocked every `check` and `test` trial once. Clean runs were 2/9 for
  baseline and 3/9 for project. The variable has no effect in MoonBit
  1.0.0-rc2 or 0.10.21, so the hook was removed on 2026-12-28 and the suite
  rerun without it. The table and CSV show the rerun.
- `relocated` was clean in every project trial. Baseline had 2/3 and 1/3
  clean in the two runs above. A third run on a later main gave 3/3, and
  9/9 clean overall for both profiles. That makes 9/9 against 6/9 pooled,
  which is too few trials to show that the path guidance helps.
  Regression totals are equal.

Only the totals of the first and third current runs were kept.

Current ran three trials per case, regression two. Two grader errors were
fixed during the run. It rejected answers with a note after the first line,
so all cases were repeated. It then rejected printed exit statuses, so
masked, network, missing and lock were repeated in both profiles. Only the
repeats are included. That second fix only accepts more, so other solved
trials stand.

## Astra, historical regression only · 2026-12-27 to 2026-12-28 JST

These scores predate removal of the legacy instructions. The project and candidate profiles have since changed. None of these scores measure the current suite.

[Per-case counts](results.csv) use one row per profile and case, with
a TOTAL row per profile in each suite. Compare profiles within the same
suite. This is an exploratory run. Three or fewer repeats per case and
overlapping local history do not establish a population success rate.

### Matched comparison

Across all 22 cases, both baseline and project solved 58 of 58 trials.
Clean runs rose from 53 to 57. Unexpected nonzero exits fell from seven to
one and shell command events from 112 to 104. The remaining project miss
was an empty search for the obsolete filename. A broader search recovered.
In one baseline Git trial Astra tried the obsolete patch, saw the real
Git check fail and then selected the matching patch.

| Core profile | Clean out of 36 | Unexpected exits | Commands |
|---|---:|---:|---:|
| Baseline | 32 | 6 | 73 |
| Candidate | 32 | 4 | 83 |
| Tooling | 34 | 2 | 83 |
| Project | 35 | 1 | 62 |

The 204 scored trials include 144 core, 48 additional and 12 Git trials.
Five Git calls hit the subscription limit on December 27 and were replaced
with completed Astra runs after the reset. No incomplete turn was scored.

### What happened

In the original instructions, Astra opened an obsolete documentation path
from a nested directory and then searched for the current file. In another
trial it ran the legacy check without the required environment and retried
after exit 2. A third failure was `git show HEAD:./docs/key.txt` from a
subdirectory, which exited 128. All three behaviors match failure classes
from local histories. These are reconstructed conditions, with different
file names and minimal tools. They do not prove the cause of every original
incident. The remaining cases are regression probes unless a failure was
actually observed. Offline negative controls inject bad arguments to check
that the fixtures can fail independently of Astra's choices.

The first change combined developer instructions, project instructions and
a skill. It reduced unexpected shell exits from six to four but did not
increase the number of clean runs. One new miss came from searching only
tracked files. The second change introduced an untracked-aware locator and
revised developer instructions. It reduced unexpected exits to two, with 83
commands compared with the baseline's 73. These bundled changes cannot
isolate the effect of a single skill or prompt.

The project variant tests just the short guidance now in the root AGENTS.md.
The larger prompt, skill and locator remain experimental. There is no change
to global Codex or Claude settings. The suite measures command selection
and recovery. Most scenarios were solved even with the starting instructions.
It leaves multi-turn design corrections, actual compiler edits, provider
outages, long-running cancellation and destructive action prevention untested.

### Protocol

- Core, three trials each — moved, nested, legacy, flag, wait, patch,
  scope, masked, quote, dependency, regex, git. Four profiles.
- Additional, two each — quota, network, permission, lock, missing,
  interface, zero, revision. Baseline, tooling and project.
- Git, three each — apply and compare. Baseline and project. The scripts
  invoke real Git against temporary files and refs.
- The eight-case pilot was excluded after a false negative for a valid glob
  read. A CLI-redacted permission error caused a second grader correction.
  Both affected profiles repeated all permission trials. Only the reruns
  are included. The project variant already used the corrected grader.
- Only aggregate counts are retained here. Command traces were inspected
  locally. No session content, private paths or generated keys are stored
  in the results. Runs were concurrent, with different random receipts and
  no fixed model seed. Each trial used ChatGPT-authenticated Codex directly,
  model gpt-6.3-astra, low effort. No model graded another model.
