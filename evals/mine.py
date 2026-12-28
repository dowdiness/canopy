"""Count diagnostic signatures in local Codex tool results. Never print inputs."""

import json
import re
from collections import Counter
from pathlib import Path

# Stable output labels only. Multiple diagnostics may occur in one result.
SIGNATURES = {
    "Missing path": ("no such file or directory", "cannot stat "),
    "Patch context": ("apply_patch verification failed", "failed to find expected lines in "),
    "Git fatal": ("fatal: ",),
    "CLI arguments": ("unexpected argument", "unrecognized option", "unrecognized arguments",
                      "unknown flag", "unknown option", "invalid option --"),
    "Missing command": ("command not found",),
    "Syntax": ("syntaxerror:", "syntax error near unexpected token",
               "unexpected eof while looking for matching"),
    "Unbound name": ("unbound identifier", "unbound type", "unbound variable",
                     "unbound field", "unbound value", "unbound package", " is unbound"),
    "Test failure": ("test failed", "tests failed", "test result: failed",
                     *(f"failed: {digit}" for digit in range(1, 10))),
    "Missing dependency": ("modulenotfounderror:", "cannot find module", "cannot find package",
                           "err_module_not_found"),
    "Network": ("could not resolve host", "econnrefused", "enotfound", "connection refused"),
    "Permission": ("permission denied", "operation not permitted"),
    "Lock": ("another git process", "could not lock", ".lock': file exists"),
    "Missing module root": ("could not find moon.mod", "not in a moonbit project",
                            "failed to locate moon.mod"),
}
FAILURE = re.compile(r"^Process exited with code [1-9]\d*|^Exit code: [1-9]\d*|^Script failed$|^apply_patch verification failed", re.M)


def classify(output):
    """Return signature set and presence of explicit failure metadata."""
    if isinstance(output, str):
        parts = [output]
    elif isinstance(output, list):
        parts = [
            item["text"] for item in output
            if isinstance(item, dict) and isinstance(item.get("text"), str)
        ]
    else:
        parts = []
    failed = False
    for part in parts:
        if FAILURE.search(part[:300]):
            failed = True
        if part.startswith("{") and "exit_code" in part:
            try:
                result = json.loads(part)
            except ValueError:
                continue
            if isinstance(result, dict):
                meta = result.get("metadata")
                code = result.get("exit_code", meta.get("exit_code") if isinstance(meta, dict) else None)
                if type(code) is int and code != 0:
                    failed = True
    body = "\n".join(parts).lower()
    hits = frozenset(
        name for name, words in SIGNATURES.items()
        if any(word in body for word in words)
    )
    return hits, failed


def scan(lines):
    session_id = None
    canopy = False
    all_hits, failed_hits = set(), set()
    malformed = results = failures = 0
    for line in lines:
        prefix = line[:256]
        if b"session_meta" not in prefix and b"call_output" not in prefix:
            continue
        try:
            event = json.loads(line)
        except ValueError:
            malformed += 1
            continue
        payload = event.get("payload")
        if not isinstance(payload, dict):
            continue
        if event.get("type") == "session_meta" and not session_id:
            session_id = payload.get("id")
            canopy = "canopy" in Path(payload.get("cwd") or "").parts
        if event.get("type") != "response_item" or payload.get("type") not in (
            "function_call_output", "custom_tool_call_output"
        ):
            continue
        results += 1
        hits, failed = classify(payload.get("output"))
        all_hits.update(hits)
        if failed:
            failures += 1
            failed_hits.update(hits)
    return session_id, canopy, frozenset(all_hits), frozenset(failed_hits), malformed, results, failures


def main():
    root = Path.home() / ".codex"
    seen = set()
    totals = Counter()
    columns = [Counter() for _ in range(4)]
    for folder in ("sessions", "archived_sessions"):
        for file in sorted((root / folder).rglob("*.jsonl")):
            totals[folder] += 1
            try:
                with file.open("rb") as lines:
                    sid, canopy, hits, failed, malformed, results, failures = scan(lines)
            except OSError:
                totals["unreadable"] += 1
                continue
            totals["malformed candidate records"] += malformed
            if not sid or sid in seen:
                totals["duplicate" if sid else "missing id"] += 1
                continue
            seen.add(sid)
            totals["unique"] += 1
            totals["Canopy"] += canopy
            totals["tool results"] += results
            totals["explicit failures"] += failures
            totals["sessions with results"] += bool(results)
            totals["Canopy with results"] += bool(results and canopy)
            totals["sessions with failures"] += bool(failures)
            totals["Canopy with failures"] += bool(failures and canopy)
            columns[0].update(hits)
            columns[1].update(failed)
            if canopy:
                columns[2].update(hits)
                columns[3].update(failed)
    print(json.dumps(dict(totals), indent=2))
    print("| Signature | Fleet | Fleet failed | Canopy | Canopy failed |")
    print("|---|---:|---:|---:|---:|")
    for name in sorted(SIGNATURES, key=lambda name: -columns[3][name]):
        print("|", name, "|", " | ".join(str(col[name]) for col in columns), "|")


if __name__ == "__main__":
    main()
