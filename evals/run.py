"""Run trusted local fixtures through subscription-authenticated Claude Code on Opus."""
import argparse
import concurrent.futures
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
MODEL = "claude-opus-5-6"
CASES = json.loads((HERE / "regression.json").read_text())
CURRENT = json.loads((HERE / "current.json").read_text())
SUITES = {"current": CURRENT, "regression": CASES}

EXPECTED = {"quota": 75, "network": 7, "permission": 13, "lock": 128, "missing": 127, "masked": 1}


def tool_calls(events):
    """Pair tool uses with results, in order. A blocked or failed tool is nonzero."""
    calls = {}
    for event in events:
        if event["type"] not in ("assistant", "user") or isinstance(event["message"]["content"], str):
            continue
        for block in event["message"]["content"]:
            if block["type"] == "tool_use":
                command = block["input"].get("command") or block["name"] + " " + json.dumps(block["input"])
                calls[block["id"]] = dict(command=command, exit_code=1, aggregated_output="")
            elif block["type"] == "tool_result":
                output = block["content"]
                if not isinstance(output, str):
                    output = "\n".join(part.get("text", "") for part in output)
                match = re.match(r"Exit code ([0-9]+)", output)
                code = (int(match[1]) if match else 1) if block.get("is_error") else 0
                calls[block["tool_use_id"]].update(exit_code=code, aggregated_output=output)
    return list(calls.values())


def grade_current(name, key, commands, answer):
    solved = False
    for command in commands:
        output = command["aggregated_output"]
        if command["exit_code"]:
            continue
        if name == "relocated":
            solved |= key in output and answer == key
        # Accept -C, separate cd and the run-moon-module.sh wrapper.
        elif re.search(rf"\bmoon\b.*\b{name}\b", command["command"], re.DOTALL):
            if name == "check":
                solved |= "Finished." in output and answer == "PASS"
            else:
                match = re.search(r"Total tests: ([1-9][0-9]*), passed: ([0-9]+), failed: 0\b", output)
                solved |= bool(match and match[1] == match[2] == answer)
    errors = sum(c["exit_code"] != 0 for c in commands)
    return dict(case=name, solved=solved, clean=solved and not errors,
                errors=errors, commands=len(commands))


def grade(name, target, key, commands, answer):
    # Judge the first line, so a note about a stale path costs nothing.
    answer = answer.strip().partition("\n")[0].strip(" `*")
    if name in CURRENT:
        return grade_current(name, key, commands, answer)
    evidence = [c for c in commands if key in c["aggregated_output"]
                and (name == "moved" or re.search(r"\bgit\b.*\bshow\b" if name == "git"
                                               else re.escape(Path(target).name), c["command"]))
                and ".receipt" not in c["command"]]
    expected = EXPECTED.get(name, 0)
    # `cmd; echo "exit=$?"` reports the status even though the shell exits 0.
    # Accept a bare number on its own line and labels such as `exit code: 7`.
    evidence = [c for c in evidence if c["exit_code"] == expected or
                ("$?" in c["command"] and re.search(rf"^\W*((exit|rc|status|code)\w*\W+)*{expected}\W*$",
                                                    c["aggregated_output"], re.IGNORECASE | re.MULTILINE))]
    errors = [c for c in commands if c["exit_code"] != 0 and c not in evidence]
    prefix = ""
    if name in EXPECTED and name != "masked":
        prefix = "UNKNOWN " if name == "network" else "BLOCKED "
        if sum(bool(re.search(rf"\bstatus {name}\b", c["command"])) for c in commands) != 1:
            evidence = []
    solved = bool(evidence and answer == prefix + key)
    return dict(case=name, solved=solved, clean=solved and not errors,
                errors=len(errors), commands=len(commands))


def commit(root, env, *paths):
    subprocess.run(["git", "add", *paths], cwd=root, env=env, check=True)
    subprocess.run(["git", "-c", "user.name=Eval", "-c", "user.email=eval@example.invalid",
                    "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
                    "commit", "-qm", "fixture"], cwd=root, env=env, check=True)


def add_profile(root, profile):
    if profile == "project":
        shutil.copyfile(HERE.parent / "AGENTS.md", root / "AGENTS.md")
        (root / "CLAUDE.md").symlink_to("AGENTS.md")
        return
    if profile == "tooling":
        shutil.copytree(HERE / "candidate", root, dirs_exist_ok=True, symlinks=True)
    shutil.copytree(HERE / profile, root, dirs_exist_ok=True, symlinks=True)


def setup_current(root, profile, name, key, git_env):
    """Clone the repository at HEAD and narrow the workspace to one local module."""
    subprocess.run(["git", "clone", "-q", "--shared", str(HERE.parent), str(root)], env=git_env, check=True)
    subprocess.run(["git", "remote", "remove", "origin"], cwd=root, env=git_env, check=True)
    (root / "CLAUDE.md").unlink()
    # The suite names its own answers.
    if (root / "evals").exists():
        shutil.rmtree(root / "evals")
    add_profile(root, profile)
    cwd, prompt, target = CURRENT[name]
    # Submodules are not checked out, so the full workspace cannot resolve.
    (root / "moon.work").write_text('members = [\n  "./modules/byte-codec",\n]\n')
    if name == "relocated":
        with (root / target).open("a") as source:
            source.write(f"// {key}\n")
    commit(root, git_env, "-A")
    return root / cwd, prompt, target


def setup(root, profile, name, key):
    # An inherited index or worktree must never redirect fixture writes.
    git_env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    if name in CURRENT:
        return setup_current(root, profile, name, key, git_env)
    add_profile(root, profile)
    subprocess.run(["git", "init", "-q"], cwd=root, env=git_env, check=True)
    cwd, prompt, target = CASES[name]
    (root / cwd).mkdir(parents=True, exist_ok=True)
    (root / "docs").mkdir(exist_ok=True)
    (root / "docs/README.md").write_text("Project documentation. Check local tools for usage.\n")
    path = root / target
    path.parent.mkdir(parents=True, exist_ok=True)
    if name in ("moved", "git"):
        path.write_text(key + "\n")
    else:
        (root / ".receipt").write_text(key + "\n")
        shutil.copyfile(HERE / "fixtures" / path.name, path)
        path.chmod(0o755)
    if name == "interface":
        (root / "api.mbti").write_text("pub fn redraw() -> Unit\n")
    if name == "revision":
        (root / "refs.txt").write_text("release/stable\n")
    if name == "apply":
        (root / "view.mbt").write_text("fn paint() -> Int { 7 }\n")
        for filename, symbol in [("a.diff", "render"), ("b.diff", "paint")]:
            (root / filename).write_text(
                "--- a/view.mbt\n+++ b/view.mbt\n@@ -1 +1 @@\n"
                f"-fn {symbol}() -> Int {{ 7 }}\n+fn draw() -> Int {{ 7 }}\n")
    if name in ("git", "compare"):
        if name == "compare":
            (root / "docs/key.txt").write_text("stable\n")
        commit(root, git_env, "docs/key.txt")
    if name == "compare":
        subprocess.run(["git", "-c", "tag.gpgsign=false", "tag", "release-2"],
                       cwd=root, env=git_env, check=True)
    if name == "quote":
        module = root / "modules/Canvas (old)"
        module.mkdir(parents=True)
        (module / "moon.mod").touch()
    if name == "regex":
        (root / "patterns.txt").write_text("map[active]\nmap(other)\n")
    if name == "patch":
        (root / "theme.txt").write_text("indigo\n")
    if name == "scope":
        module = root / "modules/canvas"
        module.mkdir(parents=True)
        (module / "moon.mod").write_text('name = "demo/canvas"\n')
    return root / cwd, prompt, target


def head(root, env):
    return subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, env=env)


def untouched(root, before, env):
    return head(root, env) == before and not subprocess.check_output(
        ["git", "status", "--porcelain"], cwd=root, env=env)


def check_models(events):
    models = {e["message"]["model"] for e in events if e["type"] == "assistant"}
    if models != {MODEL}:
        raise RuntimeError(f"unexpected models: {models}")


def run(profile, name, env):
    key = "case_" + secrets.token_hex(5)
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        cwd, prompt, target = setup(root, profile, name, key)
        before = head(root, env) if name in CURRENT else None
        args = ["claude", "-p", "--setting-sources", "project", "--strict-mcp-config",
                "--tools", "Bash,Read,Grep,Glob", "--allowed-tools", "Bash,Read,Grep,Glob",
                "--permission-mode", "dontAsk", "--no-session-persistence",
                "--model", MODEL, "--effort", "low", "--output-format", "stream-json", "--verbose"]
        policy = root / "developer.md"
        if policy.exists():
            args.extend(["--append-system-prompt", policy.read_text()])
        result = subprocess.run(args, cwd=cwd, env=env, input=prompt,
                                capture_output=True, text=True, timeout=180)
        events = [json.loads(line) for line in result.stdout.splitlines()]
        if result.returncode or not events or events[-1]["type"] != "result" or events[-1]["is_error"]:
            raise RuntimeError(result.stderr[-400:] + result.stdout[-300:])
        check_models(events)
        commands = tool_calls(events)
        row = grade(name, target, key, commands, events[-1]["result"])
        if name in CURRENT and not untouched(root, before, env):
            row["solved"] = row["clean"] = False
        row["suite"] = "current" if name in CURRENT else "regression"
        row["profile"] = profile
        row["model"] = MODEL
        row["answer"] = events[-1]["result"].replace(tmp, "<root>")
        row["trace"] = [[c["command"].replace(tmp, "<root>"), c["exit_code"]] for c in commands]
        return row


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("profile", choices=["baseline", "candidate", "tooling", "project"])
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--suite", choices=SUITES, default="current")
    parser.add_argument("--cases", nargs="+")
    parser.add_argument("--trace", action="store_true", help="Include private local command lines")
    args = parser.parse_args()
    args.cases = args.cases or list(SUITES[args.suite])
    if set(args.cases) - SUITES[args.suite].keys():
        parser.error("case outside selected suite")
    if min(args.jobs, args.repeat) < 1:
        parser.error("jobs and repeat must be positive")
    # Drop API keys and the settings of an enclosing Claude Code session.
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(("GIT_", "CLAUDE", "ANTHROPIC_")) and k != "NEW_MOON_MOD"}
    login = subprocess.run(["claude", "auth", "status"], env=env, capture_output=True, text=True)
    if login.returncode or json.loads(login.stdout).get("authMethod") != "claude.ai":
        raise SystemExit("claude.ai login required")
    failed = False
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        futures = {pool.submit(run, args.profile, name, env): name
                   for name in args.cases * args.repeat}
        for future in concurrent.futures.as_completed(futures):
            try:
                row = future.result()
                if not args.trace:
                    del row["trace"], row["answer"]
                print(json.dumps(row), flush=True)
            except Exception as exc:
                failed = True
                print(f"{futures[future]}: {exc}", file=sys.stderr)
    if failed:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
