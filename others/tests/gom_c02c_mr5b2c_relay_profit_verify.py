"""Compare matching frames and reject corrupted economic records."""
import hashlib,json,sys
from pathlib import Path
from gom_c02c_mr5b2c_relay_profit_check import audit_records,eq

root=Path(sys.argv[1])
def read(name):
    return list(map(json.loads,(root/(name+'.jsonl')).open()))
assert hashlib.sha256((root/'ref89.jsonl').read_bytes()).hexdigest()=='1ef01d9307668651037e6a0668deb7c4227127c34a1c0ae46e473b00ddbd71df'
for before,after,days in [('ref89','pA',8),('pC','pF',21)]:
    h,*r,f=read(before)
    hh,*rr,ff=read(after)
    assert len(rr)==days and f['rng']==ff['rng']==197902706 and ff['complete']
    assert h['master']==hh['master'] and h['geo']==hh['geo']
    for a,b in zip([h['initial']]+r[:days],[hh['initial']]+rr,strict=True):
        for k in ('day','digest','receipts','funds','capacity','events'):
            assert a[k]==b[k],(k,a['day'])
        for x in [a,b]:
            for p in x['contracts'].values():
                p.pop('session',None)
        assert a['contracts']==b['contracts']
    print(before,after,days,'parity OK')
h,*r,f=read('ref89')
for k,expected in {'21':43.6,'24':14.185,'44':28.435,'55':18.185}.items():
    p=r[-1]['contracts'][k]
    a,b=p['jobs']
    total=p['price']['storage']
    for i,j in enumerate((a,b)):
        duration=j['days']+(max(a['days'],b['empty_days']) if i else 0)
        total+=max(3+.25*p['load']*j['days'],j['estimate']+j.get('empty_estimate',0)+.25*duration)
    eq(total,expected)
    print(k,total,'sell remainder',p['price']['goods']-total,'buy headroom',p['quantity']*p['observation']['bid']-p['price']['goods']-total)
h,*r,f=read('pC')
row=next(x for x in r if '55' in x['contracts'])
p=row['contracts']['55']
for obj,k in [(p['price'],'second'),(p['jobs'][1],'empty_estimate'),(p['price']['duration'],1),
              (p['price']['travel'],0),(row['receipts']['55'],'remaining'),(row['fleet'][0],'cash')]:
    old=obj[k]
    obj[k]+=1
    try:
        audit_records('tamper',h,r,f)
    except AssertionError:
        pass
    else:
        raise AssertionError(k)
    finally:
        obj[k]=old
print('tamper 6/6')
