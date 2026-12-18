import json, sys
from pathlib import Path

def stable(x):
    if isinstance(x,dict):
        return {k:stable(v) for k,v in x.items() if k not in
                ('session','us','usec','usec_search','usec_quote','match_usec','elapsed','staple')}
    if isinstance(x,list):
        return list(map(stable,x))
    return x

d=Path(sys.argv[1])
with (d/'old.jsonl').open() as a,(d/'new.jsonl').open() as b:
    for i,(x,y) in enumerate(zip(a,b,strict=True)):
        x,y=map(json.loads,(x,y))
        assert stable(x)==stable(y), (i,[k for k in x if stable(x[k])!=stable(y[k])])
        if 0<i<9:
            assert x['day']==119+i and y['staple']
    assert i==9 and x==dict(day=127,complete=True,rng=197902706)
print('A02 OK')
