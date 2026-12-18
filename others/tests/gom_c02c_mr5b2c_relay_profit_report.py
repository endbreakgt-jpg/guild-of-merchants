"""Run from project root. Input directory contains ref89, pB and pC JSONL."""
import csv,json,sys
from pathlib import Path
from statistics import median
from collections import Counter
from gom_c02c_mr5b2c_relay_profit_check import audit,ranks,sizes,roads,accounts

root=Path(sys.argv[1])
out=Path(sys.argv[2])
actors,contracts,summary,cities,balances=[],[],[],[],[]
def save(name,rows):
    with Path(str(out)+'_'+name+'.csv').open('w',newline='') as f:
        w=csv.DictWriter(f,fieldnames=list(rows[0]),lineterminator='\n')
        w.writeheader()
        for row in rows:
            w.writerow({k:round(v,6) if isinstance(v,float) else v for k,v in row.items()})

for mode,file in zip('ABC',['ref89','pB','pC']):
    h,rows,end=audit(root/(file+'.jsonl'))
    assert len(rows)==21 and end['day']==140 and h['initial']['day']==119
    assert h.get('profit','off')==dict(A='off',B='guard_v1',C='floor_v1')[mode]
    baseline=(h['master'],h['geo'],h['settings'],h['areas'],h['initial']['digest'])
    if mode=='A':
        original=baseline
    assert baseline==original and h['seed']==40401 and float(h['scale'])==.025 and h['auto']
    assert end['complete'] and end['rng']==197902706
    last=rows[-1]
    for (kind,owner),cash in accounts(last).items():
        balances.append(dict(mode=mode,kind=kind,owner=owner,cash=cash))
    trips=[e['trip'] for r in rows for e in r['npc'] if 'trip' in e]
    direct=[t for t in trips if t['jobs']]
    delivered=[e['trip'] for r in rows for e in r['arrivals'] if e['trip']['jobs']]
    jobs=[j for t in delivered for j in t['jobs']]
    bg=[j for r in rows for j in r['received']['jobs']]
    parents=list(last['contracts'].values())
    done=[p for p in parents if p['state']=='delivered']
    dest=Counter(j['dest'] for j in jobs+bg+done)
    visited={a['city'] for r in rows for a in r['fleet'] if a['id'] in h['areas'] and not a['enroute']}
    plans=[e for r in rows for e in r['decisions'] if e['actor'] in h['areas']]
    relays=[e['relay'] for e in plans if 'relay' in e]
    reasons=Counter()
    for e in relays:
        reasons.update(e['counts'])
        reasons.update(e['rejected'])
    print(mode,reasons)
    for p in parents:
        a,b=p['jobs']
        dep=p.get('deposited')
        pickup=next((e['day'] for e in last['events'] if e['id']==p['job_id'] and e['event']=='pickup'),None)
        for i,j in enumerate([a,b]):
            reward=p['price'][['first','second'][i]]
            cost=j['estimate']+j.get('empty_estimate',0)
            duration=j['days']+(max(a['days'],b['empty_days']) if i else 0)
            actual=(p.get('delivered') if i else dep)
            paid=reward if j['done'] else 0
            spent=j['spent']+j.get('empty_spent',0)
            margin=p['price']['goods']-p['price']['costs']
            if p['request']['origin']=='buy':
                margin=p['observation']['bid']*p['quantity']-p['price']['goods']-p['price']['costs']
            contracts.append(dict(mode=mode,parent=p['job_id'],pid=p['pid'],qty=p['quantity'],origin=p['request']['origin'],
                payer=p['cost_payer'][1],goods=p['price']['goods'],fee=p['price']['costs'],margin=margin,storage=p['extra_paid']+p['prepaid_used'],
                actor=j['actor'],leg=i+1,estimated_days=duration,estimated_cost=cost,reward=reward,estimated_net=reward-cost,
                release=actual,actual_days=(actual or 140)-p['day'],paid=paid,spent=spent,net=paid-spent if actual else None,
                daily=(paid-spent)/(actual-p['day']) if actual else None,empty=j.get('empty_days',0),empty_cost=j.get('empty_spent',0),
                early=max(0,dep-b['hub_eta']) if i and dep and b['hub_eta'] else 0,stored=pickup-dep if i and pickup else 0))
    legs=[j for j in contracts if j['mode']==mode]
    for actor in h['areas']:
        cash=[next(a['cash'] for a in r['fleet'] if a['id']==actor) for r in [h['initial']]+rows]
        own=[t for t in trips if t['actor']==actor]
        empty=[t for t in own if not t['jobs']]
        bookings=sorted([t['departure_day'] for t in own if t['jobs']]+[p['day'] for p in parents if actor in [j['actor'] for j in p['jobs']]])
        gaps=[]
        for i,t in enumerate(empty):
            cutoff=empty[i+1]['departure_day'] if i+1<len(empty) else 141
            gaps.append(next((d-t['eta'] for d in bookings if t['eta']<=d<cutoff),None))
        ownlegs=[j for j in legs if j['actor']==actor]
        checks=[e for e in plans if e['actor']==actor]
        actors.append(dict(mode=mode,actor=actor,initial=cash[0],final=cash[-1],minimum=min(cash),delta=cash[-1]-cash[0],
            trips=len(own),empty=len(empty),empty_cost=sum(t['fare']['total'] for t in empty),
            converted=sum(g is not None for g in gaps),days_after_arrival='/'.join('-' if g is None else str(g) for g in gaps),
            return_count=sum(e['reason']=='return' for e in checks),explore=sum(e['reason']=='explore' for e in checks),
            wait=sum(e['reason']=='wait' for e in checks),cash_reject=sum(e.get('plan',{}).get('excluded',{}).get('cash',0) for e in checks),
            direct_days=sum(min(140,t['eta'])-t['departure_day'] for t in own if t['jobs']),
            relay_days=sum(j['actual_days'] for j in ownlegs),relay_empty=sum(j['empty'] for j in ownlegs),
            relay_early=sum(j['early'] for j in ownlegs)))
    for city in ranks:
        book=[(k,v) for k,v in last['book'].items() if k.startswith(city+'/') and k.endswith('/buy')]
        cities.append(dict(mode=mode,city=city,deliveries=dest[city],observed_idle=city in visited,
            household=sum(v[1] for k,v in book if '/household/' in k),industry=sum(v[1] for k,v in book if '/industry:' in k),
            open14=sum(140-v[3]>=14 for k,v in book),max_age=max([140-v[3] for k,v in book]+[0]),
            sell_rows=sum(k.startswith(city+'/') and k.endswith('/sell') for k in last['book'])))
    nets=[sum(j['reward'] for j in t['jobs'])-t['fare']['total'] for t in delivered]
    ln=[j['net'] for j in legs if j['release']]
    # Current local ask vs the preceding weekly observation delivered at day 134.
    public=next(r['morning']['book'] for r in rows if r['day']==127)
    spreads=[bid[2]-ask[2] for key,ask in last['book'].items()
        if key.startswith(last['player']['city']+'/free/') and key.endswith('/sell')
        for other,bid in public.items() if other.endswith('/'+key.split('/')[2]+'/buy')
        and not other.startswith(last['player']['city']+'/') and bid[2]>ask[2]]
    summary.append(dict(mode=mode,public_pairs=len(spreads),max_spread=max(spreads,default=0),
        direct_goods=sum(j['goods'] for j in jobs),direct_rewards=sum(j['reward'] for j in jobs),
        buyer_rewards=sum(j['reward'] for j in jobs if j['origin']=='buy'),
        seller_rewards=sum(j['reward'] for j in jobs if j['origin']=='sell'),direct_started=len(direct),direct_done=len(delivered),jobs=len(jobs),qty=sum(j['quantity'] for j in jobs),
        capacity_days=sum(t['load_used']*t['fare']['days'] for t in delivered),direct_loss=sum(n<0 for n in nets),
        direct_min=min(nets,default=0),direct_median=median(nets) if nets else 0,direct_net=sum(nets),
        direct_daily=sum(nets)/max(1,sum(t['fare']['days'] for t in delivered)),relay_started=len(parents),relay_done=len(done),
        relay_qty=sum(p['quantity'] for p in done),relay_capacity_days=sum(p['load']*sum(j['days'] for j in p['jobs']) for p in done),
        relay_loss=sum(n<0 for n in ln),relay_min=min(ln,default=0),relay_net=sum(ln),bg_jobs=len(bg),bg_qty=sum(j['quantity'] for j in bg),
        empty=len(trips)-len(direct),empty_cost=sum(t['fare']['total'] for t in trips if not t['jobs']),
        carrier_cash=sum(a['cash'] for a in last['fleet'] if a['id'] in h['areas']),escrow=94700-sum(accounts(last).values()),
        no_delivery=len(ranks)-len(dest),open14=sum(r['open14'] for r in cities if r['mode']==mode),
        household=sum(r['household'] for r in cities if r['mode']==mode),industry=sum(r['industry'] for r in cities if r['mode']==mode),
        direct_loss_reject=sum(e.get('plan',{}).get('excluded',{}).get('loss',0) for e in plans),
        candidates=sum(e['candidates'] for e in relays),search_ms=sum(e['usec_search'] for e in relays)/1000,
        quote_ms=sum(e['usec_quote'] for e in relays)/1000,scans=sum(e['scans'] for e in last['events']),
        peak_active=max(sum(p['state']!='delivered' for p in r['contracts'].values()) for r in rows),
        projection_days=sum(sum(r['projection'].values()) for r in rows),
        loss=reasons['loss'],floor_margin=reasons['floor_margin'],terms=reasons['terms'],
        median_ms=median(r['us'] for r in rows)/1000))
for name,data in [('comparison',summary),('actor_summary',actors),('contracts',contracts),('cities',cities),('balances',balances)]:
    save(name,data)
