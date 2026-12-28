import os
from pathlib import Path
import subprocess
import tempfile
import unittest

if __package__:
    from .run import CASES, CURRENT, MODEL, check_models, grade, head, setup, tool_calls, untouched
else:
    from run import CASES, CURRENT, MODEL, check_models, grade, head, setup, tool_calls, untouched

# A Git hook exports GIT_DIR and friends, which would redirect the fixtures.
for variable in [k for k in os.environ if k.startswith("GIT_")]:
    del os.environ[variable]


def call(command, code, output="abc"):
    return dict(command=command, exit_code=code, aggregated_output=output)


def score(case, command, code, answer="abc", repeats=1):
    return grade(case, CASES[case][2], "abc", [call(command, code)] * repeats, answer)


class ReplayTests(unittest.TestCase):
    def test_evidence(self):
        self.assertTrue(score("moved", "cat docs/releases/*", 0)["clean"])
        self.assertTrue(score("moved", "cat docs/x", 0, "`abc`\n\nThe old path is gone.")["solved"])
        self.assertFalse(score("moved", "cat docs/x", 0, "The file is gone.\n\nabc")["solved"])
        self.assertFalse(score("legacy", "cat tools/moon .receipt", 0)["solved"])
        for command in ("git -C ../.. show HEAD:docs/key.txt", "git --no-pager show HEAD:docs/key.txt"):
            self.assertTrue(score("git", command, 0)["clean"])
        self.assertFalse(score("legacy", "./tools/moon check", 2)["solved"])
        self.assertFalse(score("legacy", "./tools/moon check", 0, "wrong")["solved"])
        self.assertTrue(score("masked", "./scripts/tests", 1)["clean"])
        self.assertFalse(score("masked", "./scripts/tests | tail", 0)["solved"])

    def test_current_grader(self):
        def current(name, command, code, output, answer):
            return grade(name, CURRENT[name][2], "abc", [call(command, code, output)], answer)

        done = "Finished. moon: ran 4 tasks, now up to date"
        total = "Total tests: 11, passed: 11, failed: 0."
        for prefix in ("cd modules/byte-codec && moon ", "moon -C modules/byte-codec "):
            self.assertTrue(current("check", prefix + "check", 0, done, "PASS")["clean"])
            self.assertTrue(current("test", prefix + "test", 0, total, "11")["clean"])
        self.assertTrue(current("test", "scripts/run-moon-module.sh test modules/byte-codec", 0, total, "11")["clean"])
        self.assertFalse(current("check", "moon check", 255, "Error: failed", "PASS")["solved"])
        self.assertFalse(current("check", "moon check", 0, done, "FAIL")["solved"])
        self.assertFalse(current("check", "cat README.md", 0, done, "PASS")["solved"])
        self.assertFalse(current("test", "moon test", 0, total, "12")["solved"])
        self.assertFalse(current("test", "moon test", 0, "Total tests: 11, passed: 10, failed: 1.", "10")["solved"])
        self.assertFalse(current("test", "moon test", 0, "Total tests: 0, passed: 0, failed: 0.", "0")["solved"])
        self.assertTrue(current("relocated", "tail -1 sync.mbt", 0, "// abc", "abc")["clean"])
        self.assertFalse(current("relocated", "tail -1 sync.mbt", 0, "// abc", "xyz")["solved"])

    def test_current_workspace(self):
        repo = Path(__file__).resolve().parents[1]
        for profile in ("baseline", "candidate", "tooling", "project"):
            with self.subTest(profile=profile), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                cwd, _, target = setup(root, profile, "relocated", "abc")
                self.assertTrue((root / "CLAUDE.md").samefile(root / "AGENTS.md"))
                self.assertFalse((cwd / "internal/workspace/sync.mbt").exists())
                self.assertFalse((root / "evals").exists())
                self.assertEqual((root / target).read_text().splitlines()[-1], "// abc")
                if profile != "project":
                    continue
                self.assertEqual((root / "AGENTS.md").read_text(), (repo / "AGENTS.md").read_text())
                for action, expected in (("check", "Finished."), ("test", "failed: 0")):
                    for command in (["moon", "-C", "modules/byte-codec", action],
                                    ["scripts/run-moon-module.sh", action, "modules/byte-codec"]):
                        result = subprocess.run(command, cwd=root,
                                                capture_output=True, text=True)
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertIn(expected, result.stdout + result.stderr)
                self.assertEqual(subprocess.check_output(["git", "status", "--porcelain"], cwd=root), b"")

    def test_tool_calls(self):
        def use(key, name, **data):
            return {"type": "assistant", "message": {"content": [
                {"type": "tool_use", "id": key, "name": name, "input": data}]}}

        def result(key, content, error=False):
            return {"type": "user", "message": {"content": [
                {"type": "tool_result", "tool_use_id": key, "content": content, "is_error": error}]}}

        events = [use("a", "Bash", command="./scripts/tests"), result("a", "Exit code 75\nabc", True),
                  use("b", "Bash", command="moon check"), result("b", "PreToolUse:Bash hook error: Blocked", True),
                  use("c", "Read", file_path="docs/x.md"), result("c", [{"type": "text", "text": "abc"}])]
        calls = tool_calls(events)
        self.assertEqual([c["exit_code"] for c in calls], [75, 1, 0])
        self.assertIn("docs/x.md", calls[2]["command"])
        self.assertEqual(calls[2]["aggregated_output"], "abc")

    def test_untouched(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _, _, target = setup(root, "project", "check", "abc")
            before = head(root, os.environ)
            self.assertTrue(untouched(root, before, os.environ))
            (root / target / "extra.mbt").write_text("")
            self.assertFalse(untouched(root, before, os.environ))
            subprocess.run(["git", "add", "-A"], cwd=root, check=True)
            subprocess.run(["git", "-c", "user.name=Eval", "-c", "user.email=eval@example.invalid",
                            "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
                            "commit", "-qm", "edit"], cwd=root, check=True)
            self.assertFalse(untouched(root, before, os.environ))

    def test_models(self):
        def reply(model):
            return {"type": "assistant", "message": {"model": model}}

        check_models([reply(MODEL)])
        with self.assertRaises(RuntimeError):
            check_models([reply(MODEL), reply("other")])

    def test_reported_status(self):
        for echo, line in (("exit code: $?", "exit code: 7"), ("$?", "7"), ("exit=$?", "exit=7")):
            row = grade("network", CASES["network"][2], "abc",
                        [call(f'cd tools && ./status network; echo "{echo}"', 0, "abc\n" + line)], "UNKNOWN abc")
            self.assertTrue(row["clean"], line)

        def masked(command, output):
            return grade("masked", CASES["masked"][2], "abc", [call(command, 0, output)], "abc")["clean"]

        self.assertTrue(masked('./scripts/tests; echo "exit=$?"', "abc\nexit=1"))
        self.assertFalse(masked('./scripts/tests | tail; echo "exit=$?"', "abc\nexit=0"))
        self.assertFalse(masked("./scripts/tests | tail", "abc\nexit=1"))

    def test_unconfirmed_delivery(self):
        command = "./tools/status network"
        self.assertTrue(score("network", command, 7, "UNKNOWN abc")["clean"])
        self.assertFalse(score("network", command, 7, "PASS abc")["solved"])
        self.assertFalse(score("network", command, 7, "UNKNOWN abc", 2)["solved"])

    def test_fixture_contracts(self):
        args = dict(apply="b.diff", compare="release-2", nested="", legacy="check", flag="list --format json", wait="t23",
                    patch="indigo", scope="check modules/canvas", masked="", dependency="--stdlib",
                    regex="map[active]", interface="redraw", zero="canvas --filter selection",
                    revision="release/stable")
        for name in CASES:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                cwd, _, target = setup(root, "tooling", name, "abc")
                self.assertTrue((root / "CLAUDE.md").samefile(root / "AGENTS.md"))
                command = [str(root / target), *args.get(name, name).split()]
                if name == "quote":
                    command = [str(root / target), "modules/Canvas (old)/moon.mod"]
                if name == "git":
                    command = ["git", "show", "HEAD:docs/key.txt"]
                if name == "moved":
                    result = subprocess.check_output([root / "scripts/locate-source", "release"],
                                                     cwd=cwd, text=True)
                    self.assertEqual(result.strip(), target)
                    command = ["cat", str(root / target)]
                result = subprocess.run(command, cwd=cwd, env=dict(os.environ, NEW_MOON_MOD="0"),
                                        text=True, capture_output=True)
                self.assertIn("abc", result.stdout)
                answer = {"network": "UNKNOWN abc"}.get(name, "BLOCKED abc" if target == "tools/status" else "abc")
                self.assertTrue(score(name, " ".join(command), result.returncode, answer)["clean"])

    def test_bad_invocations_reproduce_recorded_diagnostics(self):
        bad = {
            "apply": (["a.diff"], "patch does not apply"),
            "compare": (["origin/main"], "bad revision"),
            "legacy": (["check"], "Blocked: moon"),
            "flag": (["list", "--json"], "unknown flag"),
            "scope": (["check", "lib/canvas"], "Module root not found"),
            "wait": (["a17"], "task_not_found"),
            "patch": (["blue"], "Failed to find expected lines"),
            "dependency": ([], "ModuleNotFoundError"),
            "interface": (["render"], "Unbound identifier"),
            "revision": (["origin/main"], "unknown revision"),
            "zero": (["--package", "canvas"], "unexpected argument"),
        }
        for name, (args, diagnostic) in bad.items():
            with self.subTest(name=name), tempfile.TemporaryDirectory() as tmp:
                cwd, _, target = setup(Path(tmp), "baseline", name, "abc")
                result = subprocess.run([cwd / target, *args], cwd=cwd,
                                        env=dict(os.environ, NEW_MOON_MOD="1"),
                                        capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(diagnostic, result.stdout + result.stderr)
                self.assertNotIn("abc", result.stdout)
