import json, sys
from pathlib import Path

def stable(x):
    if isinstance(x,dict):
        return {k:stable(v) for k,v in x.items() if k not in
                ('session','us','usec','usec_search','usec_quote','match_usec','elapsed')}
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
from collections import Counter
for label in ('old','new','quote','mixed','r1'):
    log=(d/(label+'.log')).read_text()
    assert 'ERROR' not in log and '4.3.stable.official.77dcf97d8' in log
    assert ('PASS 127' if label in ('old','new') else 'PASS') in log
def counts(label):
    with (d/(label+'.jsonl.obs')).open() as f:
        return Counter(tag for _,tag,v in map(json.loads,f))
a=counts('new')
print(a)
assert a['turn']==72 and a['consume']==a['sub']==8
assert a['forecast']==a['calendar']==1296 and a['issued']==9
assert a['direct'] and a['relay'] and a['formal']
assert counts('mixed')['formal'] and counts('quote')['attempt']
print('A03 OK')
