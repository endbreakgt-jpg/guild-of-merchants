"""Compare source-baseline prefix and audit-disabled full natural run."""
import json
import sys
from pathlib import Path
root=Path(sys.argv[1])
def read(name):
    return list(map(json.loads,(root/(name+'.jsonl')).open()))
old,off,auto,fast=map(read,('baseline','off','auto2','fast'))
assert old[0]['initial']['digest']==off[0]['initial']['digest']
assert len(old)==10 and old[-1]['complete']
for a,b in zip(old[1:-1],off[1:]):
    assert (a['day'],a['digest'])==(b['day'],b['digest'])
assert old[-1]['rng']==off[-1]['rng']
assert len(auto)==len(fast)
for a,b in zip(auto[1:-1],fast[1:-1],strict=True):
    assert (a['day'],a['digest'],a['contracts'])==(b['day'],b['digest'],b['contracts'])
assert auto[-1]==fast[-1]
print('baseline 8d / audit parity 21d OK')
