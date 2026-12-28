"""Read local Pi, Claude and T3 histories. Emit counts only."""
from collections import Counter
import json
from pathlib import Path
import sqlite3


def records(path, counts):
    with path.open("rb") as data:
        for line in data:
            try:
                yield json.loads(line)
            except ValueError:
                counts["malformed_lines"] += 1


def pi(root):
    counts, canopy = Counter(), Counter()
    indicators = ("ENOENT", "failed to run", "timed out", "Could not find",
                  "No such file", "unknown flag", "ambiguous", "Permission denied",
                  "not match", "unexpected argument", "does not exist",
                  "Could not resolve", "not a git")
    for path in root.rglob("*.jsonl"):
        seen = {"files"}
        for event in records(path, counts):
            result = event.get("message", {})
            if result.get("role") != "toolResult" or not result.get("isError"):
                continue
            tool = result.get("toolName")
            if tool in ("bash", "read", "edit", "subagent"):
                seen.add(tool)
            text = str(result.get("content", ""))[-2000:]
            seen.update(label for label in indicators if label in text)
        counts.update(seen)
        if "canopy" in str(path.relative_to(root)):
            canopy.update(seen)
    return {"all": counts, "canopy": canopy}


def claude(root):
    seen = set()
    counts = Counter()
    for path in root.rglob("*.jsonl"):
        counts["files"] += 1
        for event in records(path, counts):
            blocks = event.get("message", {}).get("content")
            if not isinstance(blocks, list):
                continue
            for block in blocks:
                if not isinstance(block, dict) or block.get("type") != "tool_result":
                    continue
                call = block["tool_use_id"]
                if call in seen:
                    continue
                seen.add(call)
                counts["results"] += 1
                if block.get("is_error"):
                    counts["errors"] += 1
                    text = str(block.get("content"))
                    if "Blocked:" in text and "NEW_MOON_MOD=0" in text:
                        counts["moon_guard"] += 1
    return counts


def t3(path):
    with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True) as db:
        return dict(db.execute("""
            SELECT type, count(*) FROM orchestration_v2_projection_turn_items
            WHERE status='failed'
            GROUP BY type
        """))


if __name__ == "__main__":
    home = Path.home()
    for reader, source in [(t3, ".t3/userdata/statev2.sqlite"),
                           (claude, ".claude/projects"), (pi, ".pi/agent/sessions")]:
        path = home / source
        print(reader.__name__, json.dumps(reader(path) if path.exists() else None), flush=True)
