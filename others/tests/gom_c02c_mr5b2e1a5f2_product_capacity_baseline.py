"""Lab C01 reader + stricter state comparison. No ET-3b provenance certification."""
import hashlib
import sys
from pathlib import Path

if not __debug__:
    raise SystemExit("assertions required")

from tools.economy_test_lab.infra_audit.c01 import iter_jsonl_records, _strip_for_state, DEFAULT_OMIT_KEYS

# Keep cargo elapsed days and any RNG observations.
OMIT = DEFAULT_OMIT_KEYS & {"session", "us", "usec", "usec_search", "usec_quote", "match_usec"}
ROOT = Path("/tmp/q5d")
REF = ROOT / "new101.jsonl"


def rows(path):
    return iter_jsonl_records(path, path.name)


def compare(left, right):
    with REF.open("rb") as f:
        assert hashlib.file_digest(f, "sha256").hexdigest() == "943ebc428dc77a4df09e345eaf18ee27db271b563761770f8dd04422961d17e2"
    for (n, a), (_, b) in zip(rows(left), rows(right), strict=True):
        if n == 1:
            assert a["seed"] == 40401
            print("master", a["master"]["fingerprint"], "geo", a["geo"], "omit", sorted(OMIT))
        state = a["initial"] if n == 1 else a
        assert state["day"] == min(118+n,239), n
        if n <= 121:
            assert {"digest", "funds", "stock"} <= state.keys()
        for obj in (a,b):
            obj.get("detail", {}).pop("elapsed", None)  # timing only, not cargo elapsed
        x, y = (_strip_for_state(obj, omit_keys=OMIT) for obj in (a,b))
        assert x == y, (n, state["day"], [k for k in x.keys() | y.keys() if x.get(k) != y.get(k)])
    assert n == 122 and a == dict(complete=True, day=239, rng=197902706)
    print(n, a)


if __name__ == "__main__":
    if len(sys.argv) == 1:
        compare(ROOT / "old101.jsonl", REF)
    elif len(sys.argv) == 2:
        compare(REF, Path(sys.argv[1]))
    else:
        raise SystemExit("usage: baseline.py [new_omitted.jsonl]")
