import csv,sys,json,math,hashlib
from pathlib import Path
from collections import Counter,defaultdict
from gom_c02c_mr5b2e1_staple_diagnosis_supply import K,city,gap,eq
from gom_c02c_mr5b2e1_staple_diagnosis_price import replacement
q=str(Path(__file__).with_name('gom_c02c_mr5b2e1_staple_diagnosis_'))
def ref(name):
    with open(q+name+'.csv') as f:
        return list(csv.DictReader(f))
def baseline(path):
    data=ref('unmet')
    left={(int(v['day']),v['city']):v for v in data}
    assert len(left)==len(data)==620
    result={}
    with open(path) as f:
        h=json.loads(next(f))
        assert h['profit']=='guard_v1' and h['seed']==40401
        for d in range(120,180):
            r=json.loads(next(f))
            assert r['day']==d
            offers=Counter()
            for key,(_,n,_,_) in r['book'].items():
                c,u,p,s=key.split('/')
                if u=='free' and s=='sell':
                    offers[p]+=n
            for c in city:
                n=gap(r,c)
                bids={p:(r['book'][k][1],r['staple'][k]) for p in K if (k:=c+'/household/'+p+'/buy') in r['staple']}
                export={p:offers[p]-r['book'].get(c+'/free/'+p+'/sell',[0,0])[1] for p in K}
                cost,p,kind,label=replacement(n,bids,1.1,r['funds']['private'][c],export)
                if n>1e-9:
                    v=left.pop((d,c))
                    eq(float(v['unmet']),n)
                    assert v['pid0']==(p or '')
                    if p:
                        eq(float(v['cost0']),cost)
                result[d,c]=(kind,label,p,n)
        assert not left and json.loads(next(f))==dict(complete=True,day=179,rng=197902706) and not f.read()
    counts=Counter(v[:2] for v in result.values())
    assert counts=={(x['unit_price'],x['quantity']):int(x['city_days']) for x in ref('constraints') if x['P']=='0'}
    assert len(result)==1440
    print('A01',counts)
    return result
if __name__=='__main__':
    baseline(sys.argv[1])
