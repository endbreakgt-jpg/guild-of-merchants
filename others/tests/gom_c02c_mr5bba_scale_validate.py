"""Validate paired runs and legacy input identity before comparing results."""
import csv
import json
import hashlib
import sys
from pathlib import Path

folder=Path(sys.argv[1])
old={'DL':'dc515e8241021c9dd2e2b95e6d2f1fdbe630ec5a649213f17556487b9d1f6d8b',
     'DLB':'dd49e70de8141503901df11d593b37d4f36af7380131077a4ccdb077aafac139'}
for name,sha in old.items():
    assert hashlib.sha256((folder/(name+'.jsonl')).read_bytes()).hexdigest()==sha

def load(name):
    with (folder/(name+'.jsonl')).open() as stream:
        header=json.loads(next(stream))
        result=[header.get('digest',header.get('initial'))]
        for row in map(json.loads,stream):
            if row.get('complete'):
                assert row['rng']==197902706 and row['day']==118+len(result)
                assert not stream.read()
                return header,result
            result.append(row['digest'])
    raise ValueError(name)

runs={n:load(n) for n in ['DL','DLB','DLBa','fast','audit','default','explicit','DLshort','old35','new35']}
for key in ['geo','meta','settings','seed','engine','mode']:
    assert runs['DL'][0][key]==runs['DLB'][0][key]==runs['DLBa'][0][key],key
for name in ('DL','DLB','DLBa'):
    assert len(runs[name][1])==121
for n,target,size in [('fast','audit',10),('audit','DLBa',10),('DLshort','DL',10),
                      ('default','DLB',10),('explicit','DLB',10),('old35','DLB',35),('new35','DLBa',35)]:
    assert runs[n][1]==runs[target][1][:size+1],n
for name in ('audit','fast','DLBa','default','explicit','DLshort'):
    scale=runs[name][0]['scale']
    assert scale=={'default':'0.05','explicit':'0.05','DLshort':'off'}.get(name,'0.025')
    assert runs[name][0]['scale_hash']==hashlib.sha256(scale.encode()).hexdigest()
a,b=[json.loads((folder/(name+'.jsonl')).read_text()) for name in ('pure','ui')]
for k in ['initial','digest','rng','complete','day']:
    assert a[k]==b[k]
for r in csv.DictReader((Path(sys.argv[2])/'player.csv').open()):
    if r['period']=='all':
        stats=json.loads((folder/'verified'/(r['mode']+'.json')).read_text())['actors']['YOU']
        for k,j in [('realized','income'),('closing_cash','cash'),('closing_cost','unsold_cost')]:
            assert abs(float(r[k])-stats[j])<1e-6
print('paired runs and player accounts OK')
