import csv, hashlib
from pathlib import Path

prefix = Path(__file__).with_name('gom_c02c_mr5b2d_logistics_evaluation_B_')
def read(name):
    path = Path(str(prefix)+name+'.csv')
    print(name, hashlib.sha256(path.read_bytes()).hexdigest())
    return list(csv.DictReader(path.open()))

windows = [(120,139),(140,159),(160,179),(120,179),(120,140)]
def select(rows, **keys):
    found = {}
    for r in rows:
        assert r['mode']=='B'
        if all(r[k]==v for k,v in keys.items()):
            w = int(r['lo']),int(r['hi'])
            assert w not in found
            found[w]=r
    assert set(found)==set(windows)
    return [found[w] for w in windows]

n=select(read('needs'),dg='DG01')
a=select(read('accounts'),kind='city_private',owner='RE0003')
for k in ('wanted','normal','substituted','unmet'):
    assert abs(sum(float(r[k]) for r in n[:3])-float(n[3][k]))<=2.01e-8
assert [round(float(n[3][k])*s,2) for k,s in zip(('wanted','unmet','fill'),(1,1,100))]==[1335.78,621.93,53.44]
assert a[2]['close']==a[3]['close']=='6383.56958508'
assert all(a[i]['close']==a[i+1]['begin'] for i in (0,1))
print('A01 OK')
