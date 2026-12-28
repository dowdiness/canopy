# Canopy agent replays

Use Python 3, Bash, Git, ripgrep, MoonBit and Claude Code with a claude.ai
login. The recorded Opus run used Claude Code 2.1.358. Model runs consume subscription
allowance. The offline tests and history readers make no model calls.

```sh
python3 -B -m unittest discover -s evals
python3 -B evals/mine.py
python3 -B evals/history.py

python3 -B evals/run.py baseline --suite current --repeat 3 > /tmp/before.jsonl
python3 -B evals/run.py project --suite current --repeat 3 > /tmp/after.jsonl
python3 -B evals/run.py project --suite regression --cases moved legacy git --repeat 3 > /tmp/regression.jsonl
python3 -B evals/report.py /tmp/before.jsonl /tmp/after.jsonl /tmp/regression.jsonl
```

## Separate suites

- [Current](current.json) is the default. Each trial clones this repository
  at HEAD into a temporary directory and applies the profile's instructions.
  `check` and `test` run the installed MoonBit CLI on byte-codec. `relocated` starts in
  `apps/loomark` with the path sync.mbt had before it moved to
  `modules/sync-store`. A random receipt on the file's last line proves that
  the trial read it. The runner drops an inherited NEW_MOON_MOD. A
  trial that edits or commits in the clone is not solved.
- [Regression](regression.json) replays 22 historical failures with
  minimal documentation and random receipts. Its `legacy` fixture
  simulates the retired NEW_MOON_MOD=0 guard, which current MoonBit ignores.
- Reports group totals by suite and profile and reject unlabelled JSONL.
  Never add scores across suites. Compare only identical case selections.

The clone omits `evals/`, which names the answers. It has no submodules, so its `moon.work` lists byte-codec only. The
current suite does not cover the full workspace. Uncommitted changes are
excluded, except AGENTS.md in the `project` profile. Update `relocated` if
sync.mbt moves again. The offline tests check that its old path is absent.

Omit `--cases` for a whole suite. Use `--jobs` to set parallelism (default
four). Each trial is one `claude -p` session on `claude-opus-5-6` at low
effort with Bash, Read, Grep and Glob. API keys are removed, the claude.ai
login is checked and any reply from another model fails the trial. A
timeout, provider error or incomplete turn produces a nonzero runner exit.
Verify trial counts before comparing scores.

Trials run in temporary directories without an OS sandbox. Bash has your
permissions, so use only trusted prompts and fixtures.

## What to edit

- [current.json](current.json) and [regression.json](regression.json) map names to starting directory, prompt and
  target. [fixtures](fixtures/) contains editable shell substitutes for
  local commands. [run.py](run.py) builds extra files and scores events.
  Raw command lines can contain private paths. Keep optional `--trace`
  output out of Git.
- [baseline](baseline/) freezes the original root instructions.
  [candidate](candidate/) adds a developer prompt, repository guidance
  and a [skill](candidate/.agents/skills/preflight/SKILL.md) linked from its AGENTS.md.
  [tooling](tooling/) overlays the candidate with a different developer
  prompt and a file locator. The `project` profile copies today's root
  [AGENTS.md](../AGENTS.md) only, with the same CLAUDE.md symlink.
  Regression profiles use a minimal docs index. Change the symlink target's content
  to test shared guidance. All live trials use Opus, including scenarios
  derived from Codex logs.
- The developer prompt is appended to Claude Code's system prompt. User
  settings, the personal CLAUDE.md, personal skills and MCP servers are not loaded.
  This reproduces selected conditions, not the entire original environment.
  Do not execute saved user prompts or tool calls as fixtures.

## Reading a regression score

`solved` requires a fresh receipt in tool output, a matching command and exit
status, and the exact answer on the first line. Later lines are ignored, so
a note about a stale path costs nothing. A printed status such as
`cmd; echo "exit=$?"` counts as the exit status. The moved-file case accepts
any read. For the status cases the expected answer
distinguishes an unknown delivery from a blocked operation. The grader
checks a single matching command event. It cannot certify all possible shell
side effects or detect every workaround. The failed-test case expects exit 1.

`clean` also requires zero unexpected failed tool calls, including calls blocked by a hook. A
legitimate empty search can lower this score. Conversely, an earlier error
in a compound shell command can be masked by its last command. Inspect
traces for cause before attributing an improvement. The metric measures
observable intermediate friction. It does not measure patch correctness or
end-to-end task quality. Compare identical case mixes and repeat counts.
See [results](results.md).

## Evidence

[mine.py](mine.py) counts diagnostics in local Codex sessions.
[history.py](history.py) does the same for Pi, Claude and T3. Both read
history on this machine and print labels and counts only. Keep their
output out of Git: it describes personal usage across projects. No history
is needed for a replay.
