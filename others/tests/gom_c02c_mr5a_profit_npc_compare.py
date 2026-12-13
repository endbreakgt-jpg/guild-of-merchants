"""Compare original MR4 A with the representative off replay, keeping economic fields."""
import json
import sys
from pathlib import Path


def normalized(row):
    row.pop("source", None)
    row.pop("usec", None)
    for event in row.get("events", []):
        event.pop("usec", None)
        assert event.pop("actor", "YOU") == "YOU"
        assert event.pop("serial", event["revision"]) == event["revision"]
    return row


left, right = map(Path, sys.argv[1:3])
with left.open() as a, right.open() as b:
    for i, (x, y) in enumerate(zip(a, b, strict=True)):
        x, y = normalized(json.loads(x)), normalized(json.loads(y))
        assert x == y, (i, [k for k in x if x[k] != y.get(k)])
    assert i == 121 and x["complete"] and x["rng"] == 197902706
print("MR4 off all 120 days match")
