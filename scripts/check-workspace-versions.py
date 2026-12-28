#!/usr/bin/env python3
"""Fail when a workspace member declares a version of another member that is not
the one in the workspace. moon builds with the local copy and never says so.

Rabbita's own members are skipped: its utilities pin older Rabbita releases.
"""
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
members = re.findall(r'^  "(.+)",$', (root / "moon.work").read_text(), re.M)
manifests = {m: (root / m / "moon.mod").read_text() for m in members}


def field(text, key):
    return re.search(rf'^{key} = "(.+)"', text, re.M)[1]


versions = {field(t, "name"): field(t, "version") for t in manifests.values()}

checked, stale = 0, []
for member, text in manifests.items():
    if member.startswith("./deps/rabbita/"):
        continue
    for name, declared in re.findall(r'^\s*"([^"@]+)@([^"]+)"', text, re.M):
        if name in versions:
            checked += 1
            if declared != versions[name]:
                stale.append(f"{member}/moon.mod: {name}@{declared}, workspace has {versions[name]}")

if stale or not checked:
    sys.exit("\n".join(stale) or "no dependencies between workspace members found")
print(f"ok: {checked} dependencies between workspace members match")
