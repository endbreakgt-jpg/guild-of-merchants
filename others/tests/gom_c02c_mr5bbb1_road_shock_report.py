"""Daily observations and period totals. Flow dates follow the action, not the file row."""
import csv
import sys
from collections import Counter,defaultdict
from pathlib import Path
from statistics import median
from math import ceil
from gom_c02c_mr5bbb1_road_shock_check import check,read,moves
from gom_c02c_mr5b1_opportunities import opportunities,sizes
from gom_c02c_mr5bba_scale_trace import trace,summarize,save

ale_run = sys.argv[3:] == ['--ale']
if ale_run:
    from gom_c02c_mr5bbb2_demand_shock_check import check
raw,out = map(Path,sys.argv[1:3])
check(raw)
out.mkdir(exist_ok=True)
focus = ['RE0001','RE0002','RE0004']
with open('data/economy_v1/household/demand_products.csv') as f:
    groups = {r['product_id']:(r['group_id'],float(r['fulfillment_per_unit'])) for r in csv.DictReader(f)}
tables = defaultdict(list)
periods = [('before',119,134),('closed',134,144),('after',144,165),('all',119,165)]


def emit(table,**values):
    tables[table].append(dict(mode=name,**values))


def account(frame):
    people = {a['id']:a for a in frame['fleet']}
    people['YOU'] = frame['player']
    lots = dict(frame['npc_lots'],YOU=frame['lots'])
    return {k:(a['cash'],sum(j['quantity']*j['cost'] for l in lots.get(k,{}).values() for j in l))
            for k,a in people.items()}


def timing(label,frames):
    times = sorted(f['usec'] for f in frames)
    emit('performance',period=label,n=len(times),median_us=median(times),
         p95_us=times[ceil(.95*len(times))-1],max_us=max(times),
         scans=sum(e.get('scans',0) for f in frames for e in f['npc']+f['arrivals']+f['background'][:2]),
         projected_days=sum(sum(f['projection'].values()) for f in frames))


if ale_run:
    periods[1] = ('shock',134,144)
    focus = ['RE0003','RE0009','RE0024']

for name in ['S0','S2' if ale_run else 'S1']:
    path = raw/(name+'.jsonl')
    h,rows = read(path)
    daily = defaultdict(Counter)
    cities = defaultdict(Counter)
    products = defaultdict(Counter)
    lanes = defaultdict(Counter)
    traders = defaultdict(Counter)
    previous = {}
    balances = account(h['initial'])
    plans = trace(path, settle_fare=True)
    tables['trace'].extend(plans)
    timing('boundary',[f for f in rows if f['day'] in (134,144)])
    last_orders = {v[0]:(k.split('/')[0],v[3]) for k,v in h['initial']['book'].items()}
    for f in rows:
        d = f['day']
        closed = bool(f['road']['graph']['closed'])
        before = opportunities(f['morning']['book'],closed)[1]
        post = opportunities(f['book'],closed)[1]
        daily[d].update(samples=1,positive=len(before),post=len(post),lost=len(before-post))
        for city,items in f['flows'].items():
            c = cities[d,city]
            c.update(private=f['funds']['private'][city],public=f['funds']['public'][city])
            for p,v in items.items():
                c.update(output=v['processing_output'],inputs=v['processing_input'])
                if p in groups:
                    group,rate = groups[p]
                    c['use_'+group] += rate*sum(v[key] for key in ('current_normal_used',
                        'current_substitute_used','deferred_normal_used','deferred_substitute_used'))
            for p,v in f['stock'][city].items():
                c.update(stock=v[3],protected=v[2])
                products[d,city,p]['stock'] += v[3]
            for p,v in f['reference'][city].items():
                products[d,city,p].update(reference=v,ref_count=1)
        for book in (f['before_delivery'],f['morning']['book'],f['book']):
            current = {v[0]:(k.split('/')[0],v[3]) for k,v in book.items()}
            for oid,(city,start) in last_orders.items():
                if oid not in current:
                    cities[d,city].update(ended=1,lifetime=d-start)
            last_orders = current
        for k,(_,qty,price,issued) in f['book'].items():
            city,use,p,side = k.split('/')
            kind,src,lead = f['sources'][k]
            c = cities[d,city]
            prod = products[d,city,p]
            if side=='buy':
                c.update(buy=qty,age=d-issued,orders=1,lead=lead)
                c['need_'+use.split(':')[0]] += qty
                prod.update(bid=price,bids=1,buy=qty,lead=lead)
                prod['src_'+(src or kind)] += 1
            else:
                c.update(sell=qty)
                prod.update(ask=price,asks=1,sell=qty)
        for city in focus:
            for p in f['reference'][city]:
                v = products[d,city,p]
                for dst in focus:
                    b = products[d,dst,p]
                    if city!=dst and v['asks'] and b['bids']:
                        v['spread_'+dst] += b['bid']/b['bids']-v['ask']/v['asks']
                        v['pairs_'+dst] += 1
        ship,arrive,_ = f['background']
        for edge,n in ship['slots'].items():
            lanes[d-1,edge,'BG'].update(slots=n,expired=ship['unused'][edge])
        for actor,t,src,fare,cargo in moves(f):
            dst,edge = fare['dest'],fare['edge']
            eta = t+fare['days']
            n = sum(cargo.values())
            cap = sum(sizes[p]*q for p,q in cargo.items())
            detour = False
            if actor!='BG':
                last = previous.get(actor)
                detour = bool(last and last[1]==src=='RE0004' and {last[0],dst}==set(focus[:2]))
                previous[actor] = (src,dst)
                if eta<=164:
                    cities[eta,dst]['visits'] += 1
            if eta<=164:
                cities[eta,dst]['cargo_arrived'] += n
            if t==164:
                continue
            lanes[t,edge,actor].update(departures=1,empty=int(not n),units=n,capacity_days=cap*fare['days'],
                travel=fare['travel'],tax=fare['tax'],toll=fare['toll'],via4=int(detour))
            emit('movement',day=t,actor=actor,edge=edge,src=src,dest=dst,eta=eta,via4=int(detour),
                 cargo='|'.join(f'{p}={q}' for p,q in cargo.items()))
        for e in f['events']+f['npc']:
            if 'side' in e:
                traders[e['day'],e['actor']][e['side']+'_orders_filled'] += e['quantity']
        now = account(f)
        for actor,(cash,cost) in now.items():
            day = d-1 if actor=='YOU' else d
            traders[day,actor].update(income=cash+cost-sum(balances[actor]),cash=cash,cost=cost)
        balances = now
    for (d,city),values in cities.items():
        daily[d].update(values)
    assert sum(v["visits"] for v in daily.values()) == sum(
        r["mode"]==name and r["actor"]!="BG" and r["eta"]<=164 for r in tables["movement"])
    for (d,a),v in sorted(traders.items()):
        emit('daily_people',day=d,actor=a,**v)
    for (d,edge,a),v in lanes.items():
        daily[d].update(v)
        emit('daily_road',day=d,edge=edge,actor=a,**v)
    for d in range(119,165):
        emit('daily',day=d,**daily[d])
    for (d,c),v in sorted(cities.items()):
        if c in focus:
            emit('local',day=d,city=c,**v)
    for tag,start,end in periods:
        timing(tag,[f for f in rows if start<=f['day']<end])
        subset = [r for r in plans if start<=r['day']<end]
        if subset:
            tables['opportunity'].append(summarize(subset,tag))
        total = Counter()
        for d in range(start,end):
            total.update(daily[d])
        emit('phase',period=tag,**total)
        for table,data,keys in [('road',lanes,['edge','actor']),('city',cities,['city']),
                                ('product',products,['city','pid']),('people',traders,['actor'])]:
            grouped = defaultdict(Counter)
            for key,v in sorted(data.items()):
                day,k = key[0],key[1:]
                if not start<=day<end or (table=='product' and (k[0] not in focus or tag=='all')):
                    continue
                grouped[k].update(v)
                if table=='people':
                    grouped[k]['cash'],grouped[k]['cost'] = v['cash'],v['cost']
            for k,v in grouped.items():
                emit(table,period=tag,**dict(zip(keys,k)),**v)
for table,records in tables.items():
    for r in records:
        for k,v in r.items():
            if isinstance(v,float):
                r[k]=round(v,6)
    save(out/(table+'.csv'),records)
