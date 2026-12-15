"""Aggregate verified runs. Opportunity estimates never reach any merchant."""
import csv
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path
from statistics import median
from gom_c02c_mr3_regional_price_check import COSTS, Definition, market_geography

raw, old, out = map(Path, sys.argv[1:4])
out.mkdir(exist_ok=True)
ranks, provinces, roads = market_geography()
mult = COSTS['rank_multipliers']
sizes = {k:int(v['carry_size']) for k,v in Definition().products.items()}
routes = defaultdict(list)
for road in roads:
    for c,d in [(road['from'],road['to']),(road['to'],road['from'])]:
        routes[c].append((d,road['days'],road['toll']))


def opportunities(book):
    # One candidate per directed adjacent pair, product and use. Ignore future fills.
    bids = defaultdict(list)
    for key,(_,qty,price,_) in book.items():
        c,b,p,side = key.split('/')
        if side == 'buy':
            bids[c,p].append((key,qty,price))
    matches, positive, imports = set(), set(), set()
    for key,(_,supply,ask,_) in book.items():
        c,b,p,side = key.split('/')
        if side != 'sell':
            continue
        for d,days,toll in routes[c]:
            if provinces[d] != 'Pilton':
                continue
            for target,qty,bid in bids[d,p]:
                k = (key,target)
                n = min(supply,qty,40//sizes[p])
                fare = 2*days*(mult[ranks[d]]+mult[ranks[c]])+2*toll
                rate = .05*sizes[p]*mult[ranks[d]]
                while n and n*(ask+rate)+fare > 500:
                    n -= 1
                if not n:
                    continue
                if provinces[c] == 'Pilton':
                    matches.add(k)
                margin = bid*(1-.03*(1+.02*(ranks[d]-5)))-ask-rate
                if n*margin > fare:
                    (positive if provinces[c]=='Pilton' else imports).add(k)
    return matches, positive, imports


def save(name, rows):
    with (out/name).open('w') as f:
        keys = list(dict.fromkeys(k for row in rows for k in row))
        writer = csv.DictWriter(f,fieldnames=keys,restval=0,lineterminator='\n')
        writer.writeheader()
        for row in rows:
            writer.writerow({k:round(v,8) if isinstance(v,float) and k != "residual" else v for k,v in row.items()})


groups = {}
with Path('data/economy_v1/household/demand_products.csv').open() as fh:
    for record in csv.DictReader(fh):
        groups[record['product_id']] = (record['group_id'],float(record['fulfillment_per_unit']))

summary, people, regional, purposes, trips, household = [],[],[],[],[],[]
lifetimes = []
scale_run = sys.argv[4:] == ['--scale']
background_run = scale_run or sys.argv[4:] == ['--background']
lanes = defaultdict(Counter)
products = defaultdict(Counter)
modes = ['DL','DLB'] if background_run else ['C','D','CL','DL']
if scale_run:
    modes.append('DLBa')
for mode in modes:
    path = (old if len(mode)==1 else raw)/(mode+'.jsonl')
    check = json.loads((raw/'verified'/(mode+'.json')).read_text())
    import hashlib
    assert check['sha256']==hashlib.sha256(path.read_bytes()).hexdigest()
    for actor,s in check['actors'].items():
        people.append(dict(mode=mode,actor=actor,**s))
    cities = {c:Counter(check.get('cities',{}).get(c,{})) for c in ranks}
    stats = Counter()
    orders = defaultdict(Counter)
    consumption = defaultdict(Counter)
    with path.open() as f:
        rows=map(json.loads,f)
        header=next(rows)
        opened = {}
        closed = set()
        durations = Counter()

        def observe_orders(snapshot, date, final=False):
            current = {v[0]:(k.split('/')[1].split(':')[0],v[3]) for k,v in snapshot.items()}
            assert len(current)==len(snapshot) and closed.isdisjoint(current)
            for oid, info in opened.items():
                if oid in current:
                    assert info == current[oid]
                else:
                    purpose, issued = info
                    durations[purpose,'closed',date-issued] += 1
                    closed.add(oid)
            opened.clear()
            opened.update(current)
            if final:
                for purpose, issued in current.values():
                    durations[purpose,'open',date-issued] += 1

        observe_orders(header['initial']['book'],119)
        for row in rows:
            if row.get('complete'):
                break
            day=row['day']
            last_fleet = row['fleet']
            if 'background' in row:
                shipped, arrived, cargo = row['background']
                for lane,n in shipped['slots'].items():
                    expired = shipped['unused'][lane]
                    lanes[mode,lane].update(slots=n,used=n-expired,expired=expired)
                    stats.update(slots=n,used=n-expired,expired=expired)
                stats.update({'reject_'+k:v for k,v in shipped['rejected'].items()})
                for j in shipped['jobs']:
                    n = j['quantity']
                    key = (mode,) + tuple(j[k] for k in ('route','src','dest','pid','purpose'))
                    products[key].update(units=n,goods=j['goods'],capacity_days=n*sizes[j['pid']]*(j['eta']-j['departure_day']))
                    if scale_run:
                        stats['bg_jobs'] += 1
                        stats['bg_capacity_days'] += n*sizes[j['pid']]*(j['eta']-j['departure_day'])
                    cities[j['src']]['bg_out'] += n
                for j in arrived['jobs']:
                    cities[j['dest']]['bg_in'] += j['quantity']
                    stats['bg_in'] += j['quantity']
                    products[(mode,) + tuple(j[k] for k in ('route','src','dest','pid','purpose'))]['received'] += j['quantity']
                stats['bg_locked'] = sum(j['goods'] for j in cargo.values())
                stats['bg_pending'] = len(cargo)
            before=row['morning']['book']
            book=row['book']
            if 'before_delivery' in row:
                observe_orders(row['before_delivery'],day)
            observe_orders(before,day)
            observe_orders(book,day,day==239)
            matches,positive,imports=opportunities(before)
            post=opportunities(book)[1]
            stats.update(matches=len(matches),positive=len(positive),after_npc=len(post),
                         lost=len(positive-post),added=len(post-positive))
            for k,target in post:
                cities[target.split('/')[0]]['pilton_inbound_positive']+=1
            for c,items in row['flows'].items():
                for p,flows in items.items():
                    cities[c]['workshop_output']+=flows['processing_output']
                    cities[c]['workshop_input']+=flows['processing_input']
                    if p in groups:
                        group,rate=groups[p]
                        for key in ['current_normal_used','current_substitute_used','deferred_normal_used','deferred_substitute_used']:
                            consumption[group][key]+=rate*flows[key]
            sales=defaultdict(list)
            for key,(oid,q,price,issued) in book.items():
                city,buyer,p,side=key.split('/')
                label=buyer.split(':')[0]
                age=day-issued
                if scale_run:
                    cities[city][side+'_age_sum'] += age
                    cities[city][side+'_order_days'] += 1
                    if day == 239:
                        cities[city][side+'_end_qty'] += q
                counts=orders[label]
                counts.update(rows=1,units_days=q,price_sum=price,age_sum=age,aged14=int(age>=14))
                counts['max_age']=max(counts['max_age'],age)
                cities[city][side+'_units_days']+=q
                cities[city][label+'_units_days']+=q
                if side=='sell':
                    sales[p].append((city,q,price))
            for key,(_,q,bid,_) in book.items():
                c,b,p,side=key.split('/')
                if side!='buy':
                    continue
                local=[(s,qty,price,d) for s,qty,price in sales[p] for dest,d,_ in routes[s] if dest==c]
                if not sales[p]:
                    reason='no_sell'
                elif not local:
                    reason='distant_only'
                elif min(x[2] for x in local)>bid:
                    reason='bid_below_ask'
                else:
                    possible=False
                    for src,qty,ask,days in local:
                        units=min(qty,q,30//sizes[p])
                        fee=3+.25*days*sizes[p]*units
                        possible |= units>0 and ask<=bid and (ask*units>fee or ask*units+fee<=bid*units)
                    reason='residual_pair' if possible else 'reward_or_capacity'
                cities[c][reason]+=1
                stats[reason]+=1
            for e in row['npc']:
                if 'trip' not in e:
                    continue
                t=e['trip']
                jobs=t['jobs']
                fee=t['fare']
                reward=sum(j['reward'] for j in jobs)
                stats.update(trips=1,empty=int(not jobs),mixed=int(len(jobs)>1),jobs=len(jobs),
                     load_days=t['load_used']*fee['days'],cap_days=30*fee['days'],
                     red_loaded=int(bool(jobs) and fee['total']>reward))
                cities[t['src']]['full_departures']+=int(t['load_used']==30)
                trips.append(dict(mode=mode,day=day,id=t['movement_id'],actor=e['actor'],src=t['src'],
                    dst=t['dest'],eta=t['eta'],jobs=len(jobs),load=t['load_used'],fee=fee['total'],
                    reward=reward,goods=sum(j['goods'] for j in jobs),buy=sum(j['origin']=='buy' for j in jobs),
                    sell=sum(j['origin']=='sell' for j in jobs),fulfilled=int(t['eta']<=239)))
    assert row['complete'] and row['day']==239
    if background_run:
        stats['carrier_delivered'] = stats['jobs'] - sum(len(a.get('carrier_job',{}).get('jobs',[])) for a in last_fleet)
    for (purpose,status,age),count in sorted(durations.items()):
        lifetimes.append(dict(mode=mode,purpose=purpose,status=status,age=age,orders=count))
    for k,v in orders.items():
        purposes.append(dict(mode=mode,purpose=k,mean_age=v['age_sum']/v['rows'],mean_price=v['price_sum']/v['rows'],**v))
    for group,v in consumption.items():
        household.append(dict(mode=mode,group=group,total=sum(v.values()),**v))
    for c,v in cities.items():
        regional.append(dict(mode=mode,city=c,province=provinces[c],**v))
    player=check['actors']['YOU']
    summary.append(dict(mode=mode,opening=93500 if len(mode)==1 else 94700,residual=check['residual'],
        player_income=player['income'],player_cost=player['unsold_cost'],delivered=check.get('delivered',0),
        locked=check.get('pending',0),rng=check['rng'],**stats))
save('comparison.csv',summary)
save('actors.csv',people)
save('cities.csv',regional)
save('orders.csv',purposes)
if background_run:
    if scale_run:
        save('roads.csv',[dict(mode=m,route=r['route_id'],**lanes[m,r['route_id']]) for m in modes[1:] for r in roads])
    else:
        save('roads.csv',[dict(route=r['route_id'],**lanes['DLB',r['route_id']]) for r in roads])
    save('products.csv',[dict(route=r,src=c,dst=d,pid=p,purpose=b,**v,**({'mode':m} if scale_run else {})) for (m,r,c,d,p,b),v in sorted(products.items())])
else:
    save('trips.csv',trips)
save('household.csv',household)
save('lifetimes.csv',lifetimes)
