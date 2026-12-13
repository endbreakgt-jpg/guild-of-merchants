"""Read serial driver outputs. Nearest-rank p95, median p50, milliseconds."""
import csv
import json
import math
from pathlib import Path
from statistics import median, mean
import sys

root = Path(sys.argv[1])
out = csv.writer(sys.stdout, lineterminator="\n")
out.writerow(["run", "metric", "n", "mean_ms", "p50_ms", "p95_ms", "max_ms", "total_ms"])


def emit(metric, values):
    a = sorted(values)
    if a:
        out.writerow([name, metric, len(a), *(round(v / 1000, 3) for v in (
            mean(a), median(a), a[math.ceil(.95 * len(a)) - 1], a[-1], sum(a)))])


for version in ("old", "new"):
    for kind in ("A", "B", "C", "D", "base", "chain", "ui", "long", "off", "profit_v1"):
        name = version + "-" + kind
        with (root / (name + ".jsonl")).open() as f:
            rows = list(map(json.loads, f))
        assert rows[-1]["complete"] and rows[-1]["rng"] == 197902706
        if len(rows) == 1:
            trip = "base" if kind == "off" else "chain"
            paired = list(map(json.loads, (root / (version + "-" + trip + ".jsonl")).open()))
            assert rows[0]["initial"] == paired[0]["initial"] and rows[0]["digest"] == paired[-2]["digest"]
            for n in (1, 3, 5, 7):
                emit("prefix_" + str(n), [rows[0]["prefix_us"][n - 1]])
            continue
        days = rows[1:-1]
        elapsed = [d["us"] for d in days]
        emit("day", elapsed)
        emit("digest", [d["audit_us"] for d in days])
        emit("trade", [e["usec"] for d in days for k in ("events", "npc") for e in d[k] if "key" in e])
        if kind in ("C", "D", "long", "chain", "ui"):
            emit("actors", [sum(e["usec"] for e in d["decisions"]) for d in days])
        if kind == "long":
            for lo, hi in ((0, 0), (1, 3), (4, math.inf)):
                emit("npc_" + str(lo), [d["us"] for d in days if lo <= sum("key" in e for e in d["npc"]) <= hi])
            for n in (3, 5, 7):
                emit("window_" + str(n), [sum(elapsed[i:i+n]) for i in range(len(days)-n+1)])
