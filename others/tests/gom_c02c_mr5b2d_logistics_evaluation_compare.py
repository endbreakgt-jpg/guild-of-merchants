"""Cross-check exported independent tables, create paired period comparison."""
import csv,sys
from collections import Counter
from math import isclose

prefix=sys.argv[1]
def read(mode,name):
    with open(prefix+'_'+mode+'_'+name+'.csv') as f:return list(csv.DictReader(f))
def same(x,y):
    assert isclose(float(x),float(y),rel_tol=1e-8,abs_tol=1e-5),(x,y)
def total(items,key):return sum(float(x[key]) for x in items)

result=[]
for mode in 'BC':
    def get(name):return read(mode,name)
    daily=get('daily')
    assert len(daily)==60
    for x in get('comparison'):
        lo,hi=int(x['lo']),int(x['hi'])
        def section(name):return [r for r in get(name) if (int(r['lo']),int(r['hi']))==(lo,hi)]
        def within(name):return [r for r in get(name) if lo<=int(r['day'])<=hi]
        cities=section('cities')
        assert len(cities)==24
        for k,t in [('direct','qty'),('relay','relay_qty'),('bg','bg_qty')]:
            same(total(cities,k),x[t])
        for k,t in [('hh_short','house_short'),('input_short','input_short')]:
            same(total(cities,k),x[t])
        for region in ('Pilton','East-havn','Stormcape'):
            x[region+'_units']=sum(total([r for r in cities if r['region']==region],key) for key in ('direct','relay','bg'))
        for r in section('ledger'):x[r['unit']+'_delta']=r['delta']
        for r in section('needs'):x[r['dg']+'_fill']=r['fill']
        offers=within('offers')
        same(len(offers),x['positive'])
        same(len(set(r['day'] for r in offers)),x['op_days'])
        for r in offers:
            same(r['net'],int(r['qty'])*(float(r['bid'])*(1-float(r['tax']))-float(r['ask']))-float(r['fare']))
        assert len(set((r['day'],r['dest'],r['pid']) for r in offers))==len(offers)
        if hi-lo==59:
            same(total(get('fees'),'paid'),float(x['direct_pay'])+float(x['relay_pay']))
            for side in ('buy','sell'):x[side+'_paid']=total([r for r in get('fees') if r['origin']==side],'paid')
            for a in section('needs'):
                cells=[r for r in section('house') if r['dg']==a['dg']]
                for k in ['wanted','normal','substituted','unmet']:same(total(cells,k),a[k])
            for n in ('qty','delta','direct_pay','relay_pay','net','house_short','input_short','positive'):
                same(total(get('comparison')[:3],n),x[n])
        result.append(x)
with open(prefix+'_comparison.csv','w',newline='') as f:
    writer=csv.DictWriter(f,fieldnames=list(dict.fromkeys(k for r in result for k in r)),lineterminator='\n')
    writer.writeheader()
    writer.writerows(sorted(result,key=lambda r:(r['lo'],r['hi'],r['mode'])))
print('cross-check OK')
