"""Generate daily evidence and check physical limits at consumption, without another Godot run."""
from gom_c02c_mr5b2e1_staple_diagnosis_supply import load, save, city, K, eq, Counter, master
from gom_c02c_mr5b2e1_staple_diagnosis_price import M, replacement

h,rows=load()
assert all(x['initial_flow']!='F' for x in master('economy_v1/products') if x['product_id'] in K)
dg=[x for x in master('economy_v1/household/demand_products') if x['group_id']=='DG01']
assert {x['quality_tier'] for x in dg}=={'0'}
assert next(x for x in master('economy_v1/household/household_policy') if x['group_id']=='DG01')['substitute_cap']=='1'
by_day=[]
actual=[]
cross=Counter()
for r in rows:
    d=r['day']
    for c in city:
        tiers=[t['current'] for t in r['detail']['classes'][c+':DG01'].values()]
        missing=sum(v['unmet'] for v in tiers)
        met=sum(v['normal']+v['substituted'] for v in tiers)
        free=0
        for p,k in K.items():
            f=r['flows'][c].get(p,{})
            assert all(f.get(name,0)==0 for name in ('business_used','public_used','deferred_normal_used','deferred_substitute_used'))
            free+=f.get('closing',0)*k
        if missing>1e-9:
            for t in tiers:
                if t['unmet']>1e-9:
                    assert all(t['products'][p]['wanted']>0 for p in K)
            # Same quality, strictly positive shares, no cap below 100%.
            # A product with unmet normal demand has exhausted its normal stock.
            # Every other product could be substituted until its permitted stock runs out.
        supply='full' if missing<=1e-9 else 'partial' if met>1e-9 else 'empty'
        wallet=r['funds']['private'][c]
        bids={p:(r['book'][key][1],r['staple'][key]) for p in K if (key:=c+'/household/'+p+'/buy') in r['staple']}
        exports=Counter()
        for key,(_,n,_,_) in r['book'].items():
            place,use,item,side=key.split('/')
            if place!=c and side=='sell' and use=='free':
                exports[item]+=n
        line=[d,c,supply,met,missing,free,wallet]
        for i,m in enumerate(M):
            cost,pid,s,label=replacement(missing,bids,m,wallet,exports)
            cross[i,supply,s]+=1
            line.extend([pid if missing>1e-9 else None,cost if missing>1e-9 else None])
        if missing>1e-9:
            by_day.append(line)
    for e in r['npc']:
        trip=e.get('trip',{})
        jobs=trip.get('jobs',[])
        targets=[j for j in jobs if j['pid'] in K and j['purpose']=='household']
        if not targets:
            continue
        rewards=sum(j['reward'] for j in jobs)
        assert rewards>=trip['fare']['total']-1e-8
        for j in targets:
            eq(j['reward'],3+.25*j['size']*trip['fare']['days']*j['quantity'])
            actual.append((d,e['actor'],j['movement_id'],j['job_id'],j['src'],j['dest'],j['pid'],j['quantity'],j['origin'],j['goods'],j['reward'],len(jobs),rewards,trip['fare']['total']))
save('unmet','day city state met unmet leftover cash '+' '.join(f'pid{i} cost{i}' for i in range(5)),by_day)
save('joint','P supply funds city_days',[(*key,n) for key,n in sorted(cross.items())])
save('accepted','day actor movement job src dest pid qty origin goods reward jobs trip_reward trip_cost',actual)
