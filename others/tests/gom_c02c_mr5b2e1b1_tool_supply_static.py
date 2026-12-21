from gom_c02c_mr5b2e1b1_tool_supply_supply import *


def simulate(state,out):
    rated=rates()
    grain=sorted(set(site for site,p in rated if site.endswith('B_GRAIN')))
    ref=read(ROOT/(PREV+'economy.csv'))
    result=[]
    mines=[]
    primary=rated['RE0014:B_IRON',ORE]['rated']
    secondary=rated['RE0015:B_IRON',ORE]['rated']
    demand=rated['RE0016:IRON:1',IRON]['rated']*3
    for lo,hi in windows:
        n=hi-lo+1
        row=next(x for x in ref if x['mode']=='R1' and int(x['lo'])==lo and int(x['hi'])==hi)
        nominal=0
        adjusted=Counter()
        totals=Counter()
        for d in range(lo,hi+1):
            r=state[d]
            ind=r['detail']['industry']
            for site in grain:
                a=ind['base'][site]
                claim=ind['maintenance'][site+':PR057:maintenance']
                eq(a['equipment'],a['rate'])
                for p,q in a['outputs'].items():
                    norm=rated[site,p]['rated']
                    eq(norm,a['nominal_outputs'][p])
                    nominal+=norm*K[p]
                    last=0
                    for low in LIMITS:
                        est=norm*factor(low,claim['fulfillment'],claim['cycle_started'])
                        if low==.5:
                            eq(est,q)
                        assert last<=est+EPS and est<=norm+EPS
                        last=est
                        adjusted[low]+=est*K[p]
            for site in ('RE0014','RE0015'):
                totals[site]+=ind['base'][site+':B_IRON']['outputs'][ORE]
            totals['ore_used']+=ind['recipes']['RE0016:IRON:1']['inputs'][ORE]['used']
            for c,items in r['flows'].items():
                for p,k in K.items():
                    f=items.get(p,Counter())
                    totals['net']+=k*(f['base_output']+f['processing_output']-f['processing_input']-
                        sum(f[t+'_used'] for t in ('maintenance','supplement','public','business')))
            for k,x in r['detail']['classes'].items():
                if k.endswith(':DG01'):
                    totals['want']+=sum(i['current']['wanted'] for i in x.values())
        eq(totals['net'],float(row['net']))
        eq(totals['want'],float(row['wanted']))
        for low in LIMITS:
            delta=adjusted[low]-adjusted[.5]
            ratio=100*(totals['net']+delta)/totals['want']
            if low==.5:
                eq(ratio,float(row['net_pct']))
            result.append(dict(lo=lo,hi=hi,L=low,rated=nominal,base=adjusted[low],delta=delta,
                net_fixed=totals['net']+delta,wanted=totals['want'],ratio_pct=ratio))
        eq(adjusted[1.],nominal)
        for kind,main,sub,need in [('rated',primary*n,secondary*n,demand*n),
                                    ('observed_output',totals['RE0014'],totals['RE0015'],totals['ore_used'])]:
            eq(main+sub-sub,main)
            mines.append(dict(lo=lo,hi=hi,basis=kind,main=main,secondary=sub,normal=main+sub,
                stopped=sub,delta=-main,reference_need=need,sub_pct=None if not need else 100*sub/need,
                gap=max(0,need-sub),vs_rated_gap=max(0,demand*n-sub)))
    write(out,'sensitivity',result)
    write(out,'mines',mines)
    print('sensitivity PASS')


if __name__=='__main__':
    assert __debug__
    simulate(load(Path(sys.argv[1])),sys.argv[2])
