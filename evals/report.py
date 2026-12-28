"""Aggregate JSONL from run.py, keeping different cases and profiles visible."""
from collections import defaultdict
import fileinput
import json

if __package__:
    from .run import SUITES, MODEL
else:
    from run import SUITES, MODEL


def summarize(rows):
    groups = defaultdict(list)
    for row in rows:
        suite = row["suite"]
        if (suite not in SUITES or row["model"] != MODEL or row["case"] not in SUITES[suite]
                or any(type(row[k]) is not bool for k in ("solved", "clean"))
                or any(type(row[k]) is not int or row[k] < 0 for k in ("commands", "errors"))
                or row["clean"] != (row["solved"] and row["errors"] == 0)):
            raise ValueError("Invalid result")
        groups[suite, row["profile"], row["case"]].append(row)
        groups[suite, row["profile"], "TOTAL"].append(row)
    return [(suite, profile, name, len(group), *(sum(r[k] for r in group)
            for k in ("solved", "clean", "errors", "commands")))
            for (suite, profile, name), group in sorted(groups.items())]


if __name__ == "__main__":
    print("suite,profile,case,runs,solved,clean,errors,commands")
    for result in summarize(json.loads(line) for line in fileinput.input()):
        print(*result, sep=",")
