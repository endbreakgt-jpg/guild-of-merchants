"""Process only a completed B file. Prefix for generated CSVs is argv[2]."""
from gom_c02c_mr5b2e1a1_order_dispatch_base import *
from gom_c02c_mr5b2e1_staple_diagnosis_supply import holdings
from gom_c02c_mr5b2a_relay_foundation_check import physical
from gom_c02c_mr5b2d_logistics_evaluation_check import audit
from gom_c02c_mr5b2e1_staple_diagnosis_supply import days

def unique(dst,key,value):
    assert key not in dst,key
    dst[key]=value

def observe(path,n=60):
    acts=defaultdict(lambda:defaultdict(list))
    fc,cal,orders,access,subs,turns={},{},{},{},{},{}
    tags=Counter()
    for t,tag,a in map(json.loads,open(str(path)+'.obs')):
        tags[tag]+=1
        if tag in ('calendar','forecast'):
            unique(cal if tag=='calendar' else fc,tuple(a[:3]),a[3:])
        elif tag in ('issued','consume','sub'):
            unique({'issued':orders,'consume':access,'sub':subs}[tag],a[0],a[1:])
        elif tag=='turn':
            assert t==a[0]*10+a[1]
            unique(turns,t,a)
        elif tag!='end':
            assert t in turns
            acts[t][tag].append(a)
    print('tags',tags)
    assert set(fc)==set(cal)=={(d,c,p) for d in range(119,120+n) for c in city for p in K}
    assert set(turns)=={d*10+i for d in range(120,120+n) for i in range(9)}
    assert set(access)==set(subs)==set(range(120,120+n))
    assert set(orders)==set(range(119,120+n))
    return fc,cal,orders,access,subs,turns,acts

def invalid(fn,*args):
    try:
        fn(*args)
    except AssertionError:
        return
    raise AssertionError('bad input accepted')

def main():
    path=Path(sys.argv[1])
    h,rows,footer=audit(path)
    days(rows,60)
    assert footer==dict(day=179,complete=True,rng=197902706)
    fc,cal,orders,access,subs,turns,acts=observe(path)
    expected=baseline(path)
    totals=Counter()
    for r in rows:
        d=r['day']
        assert len(r['decisions'])==9
        for i,e in enumerate(r['decisions']):
            t=d*10+i
            assert turns[t][2]==e['actor']
            assert len(acts[t]['direct'])==int('plan' in e and e['actor'] in h['areas'])
            assert len(acts[t]['formal_relay'])==e.get('relay',{}).get('attempts',0)
        assert len(access[d][0])==24
        for c in city:
            sub=sum(v['fulfillment'] for v in subs[d][0] if v['city_id']==c and v['phase']=='current')
            tier=r['detail']['classes'][c+':DG01']
            eq(sub,sum(v['current']['substituted'] for v in tier.values()))
            totals['wanted']+=sum(v['current']['wanted'] for v in tier.values())
            totals['unmet']+=gap(r,c)
            for p,k in K.items():
                v=fc[d,c,p][0]
                lead,end,log=cal[d,c,p]
                eq(sum(q for offset,_,q,x in log if offset<=end),v['requested'])
                eq(sum(max(0,q-x) for offset,_,q,x in log if offset<=end),v['deficit'])
                key=c+'/household/'+p+'/buy'
                assert orders[d][0].get(key,{}).get('open_qty',0)==v['qty']
                f=r['flows'][c].get(p,Counter())
                assert f['current_normal_used']+f['current_substitute_used']<=access[d][0][c].get(p,0)+1e-7
                totals['net']+=k*(f['base_output']+f['processing_output']-f['processing_input']-f['maintenance_used']-f['supplement_used']-f['business_used']-f['public_used'])
    totals['increase']=sum(k*(sum(holdings(rows[-1],p))-sum(holdings(h['initial'],p))) for p,k in K.items())
    print('C01',totals)
    assert [round(totals[x],2) for x in ['wanted','unmet','net','increase']]==[1335.78,621.93,1109.52,395.67]
    invalid(days,rows[1:],60)
    invalid(unique,turns,1200,[])
    r=next(row for row in rows if row['receipts'])
    invalid(physical,dict(r,receipts={}))
    invalid(physical,dict(r,funds=dict(r['funds'],player=501)))
    print('negative controls OK')
if __name__=='__main__':
    main()
