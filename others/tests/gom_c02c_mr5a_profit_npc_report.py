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
            writer.writerow({k:round(v,8) if isinstance(v,float) else v for k,v in row.items()})


comparison, traders, cities, products = [], [], [], []
load_times = []
for mode in 'ABCD':
    summary = json.loads((raw/'result'/(mode+'.json')).read_text())
    if mode == 'A':
        reference = summary
    assert all(summary[k] == reference[k] for k in ('engine','seed','settings','geo','days','rng'))
    counts = Counter()
    buckets = defaultdict(list)
    durations = defaultdict(list)
    path = old/('mr4-'+mode+'.jsonl') if mode in 'AB' else raw/(mode+'.jsonl')
    with path.open() as f:
        header = json.loads(next(f))
        assert header['source'] == summary['source']
        for i in range(120):
            frame = json.loads(next(f))
            morning = frame.get('morning',frame)['book']
            matches,positive,imports = opportunities(morning)
            closing = opportunities(frame['book'])[1]
            counts.update(matches=len(matches),positive=len(positive),outside_positive=len(imports),
                          after_npc=len(closing),lost=len(positive-closing),added=len(closing-positive))
            morning_time = sum(a['usec'] for a in frame.get('decisions',[]))
            trades = sum('key' in event for event in frame.get('npc',[]))
            buckets[trades].append(frame['usec'])
            durations['daily'].append(frame['usec'])
            durations['npc_total'].append(morning_time)
            durations['outside_actions'].append(frame['usec']-morning_time)
            for event in frame['events']+frame.get('npc',[]):
                if 'key' in event:
                    durations['trade'].append(event['usec'])
            counts['daily_virtual'] += sum(frame['projection'].values())
            counts['daily_cities'] += len(frame['projection'])
    for trades, values in sorted(buckets.items()):
        load_times.append(dict(mode=mode,npc_trades=trades,days=len(values),
                               median_ms=median(values)/1000,max_ms=max(values)/1000))
    for metric,values in durations.items():
        counts[metric+'_median_ms'] = median(values)/1000
        counts[metric+'_max_ms'] = max(values)/1000
    comparison.append(dict(mode=mode,days=120,**counts))
    for name,s in summary['actors'].items():
        traders.append(dict(mode=mode,actor=name,days=120,**s))
    by_city,by_product = defaultdict(Counter),defaultdict(Counter)
    with (raw/'result'/(mode+'.csv')).open() as f:
        for row in csv.DictReader(f):
            name = row['measure']
            if name.startswith('delivery_industry:'):
                name = 'delivery_'+name.split(':')[-1]
            for counter in (by_city[row['city']],by_product[row['product']]):
                counter[name] += float(row['amount'])
    for c,v in sorted(by_city.items()):
        cities.append(dict(mode=mode,city=c,province=provinces[c],**v))
    for p,v in sorted(by_product.items()):
        products.append(dict(mode=mode,product=p,**v))

save('comparison.csv',comparison)
save('actor.csv',traders)
save('city.csv',cities)
save('product.csv',products)
save('daily_cost.csv',load_times)
