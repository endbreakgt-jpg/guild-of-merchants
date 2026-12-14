"""Compare every non-timing field. Never accept incomplete runs."""
import hashlib
import json
import sys
from pathlib import Path


def clean(row):
    if row.get("kind") == "ui":
        row["kind"] = "chain"  # same competition trip through the UI
    for k in ('source', 'setup_us', 'audit_us', 'us', 'prefix_us', 'usec'):
        row.pop(k, None)
    for k in ('events','npc','decisions'):
        for e in row.get(k, []):
            e.pop('usec', None)
    return row


def check(a, b):
    with a.open() as left, b.open() as right:
        for i,(x,y) in enumerate(zip(left,right,strict=True)):
            x,y = clean(json.loads(x)),clean(json.loads(y))
            assert x == y, (a,b,i,[k for k in x.keys() | y.keys() if x.get(k) != y.get(k)])
        assert x['complete'] and x['rng'] == 197902706
        if i:
            assert i == x['day']-119+1 and x['day'] in (126,127,129,154,239)
    print(b.name,'OK',x['day'],x['rng'],hashlib.sha256(b.read_bytes()).hexdigest())


if __name__ == '__main__':
    check(*map(Path,sys.argv[1:]))
