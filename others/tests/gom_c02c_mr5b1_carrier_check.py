"""Replay public information, all physical movements, order changes and double entries."""
import csv
import hashlib
import json
import sys
from collections import Counter, defaultdict
from copy import deepcopy
from pathlib import Path
from statistics import median
from time import perf_counter
from gom_c02c_mr3_regional_price_check import market_geography, Definition, COSTS, CREATED, CONSUMED

start = perf_counter()
path, out = map(Path, sys.argv[1:3])
out.mkdir(exist_ok=True)
ranks, provinces, roads = market_geography()
with Path("data/economy_v1/cities.csv").open(encoding="utf-8-sig") as source:
    effective = {r["city_id"]:int(r["rank_candidate"]) for r in csv.DictReader(source)}
with Path("data/economy_v1/products.csv").open(encoding="utf-8-sig") as source:
    fresh = {r["product_id"] for r in csv.DictReader(source) if r["decay_review"]=="H"}
sizes = {k: int(v['carry_size']) for k, v in Definition().products.items()}
homes = dict(YOU='RE0001', NPC02='RE0002', NPC04='RE0010', NPC06='RE0017')
carriers = dict(NPC01='RE0001',NPC03='RE0009',NPC05='RE0016',NPC07='RE0020',NPC08='RE0023',NPC09='RE0012')
homes = dict(YOU=homes.pop('YOU'),**dict(sorted((homes|carriers).items())))
actors = {}
peak = 0
serial = rev = 0
city_totals = defaultdict(Counter)
times = defaultdict(list)
weekly = {}
digests = []
touched = {}


def eq(a, b):
    global peak
    peak = max(peak, abs(a-b))
    assert abs(a-b) <= 1e-6, (day, a, b)


def physical(row):
    free, assigned, protected, qty = row
    assert min(free, protected, qty, *assigned.values()) >= 0 and protected <= free + 1e-8
    eq(free + sum(assigned.values()), qty)
    return qty


def known(city):
    return {k: tuple(v) for k, v in book.items() if k.startswith(city + '/')}


class Actor:
    def __init__(self, name):
        self.name = name
        self.player = name == 'YOU'
        self.city = homes[name]
        self.start = self.cash = 500 if self.player else 200
        self.cap = 40 if self.player else 30
        self.lots = defaultdict(list)
        self.cargo = Counter()
        self.visits = {}
        self.dest = ''
        self.arrival = 0
        self.stats = Counter()
        self.pending = []

    def used(self):
        return sum(sizes[p]*n for p, n in self.cargo.items())

    def check(self, actual, lots):
        assert self.city == actual['city'] and self.dest == actual['dest']
        assert self.arrival == actual['arrival_day'] and bool(self.arrival) == actual['enroute']
        assert self.cap == actual['cap'] and self.used() <= self.cap and self.cash >= 0
        assert not actual['key_items'] and +self.cargo == actual['cargo']
        eq(self.cash, actual['cash'])
        if lots is not None:
            assert lots.keys() == (+self.cargo).keys()
            for p, items in lots.items():
                assert sum(r['quantity'] for r in items) == self.cargo[p]
                for r, (c, n, cost, d) in zip(items, self.lots[p], strict=True):
                    assert (r['city'], r['quantity'], r['day']) == (c, n, d)
                    eq(r['cost'], cost)
        s = self.stats
        s['cash'] = self.cash
        s['unsold_cost'] = sum(n*cost for items in self.lots.values() for c,n,cost,d in items)
        s['income'] = s['reward']+s['gross']-s['sale_tax']-s['cogs']-s['travel']-s['road_tax']-s['toll']
        eq(s['paid'], s['cogs'] + s['unsold_cost'])
        eq(s['income'], self.cash-self.start+s['unsold_cost'])

    def arrive(self):
        if self.arrival == day:
            self.city, self.dest, self.arrival = self.dest, '', 0

    def act(self, events, intel, plan, reason):
        assert len(events) <= 10 and sum(e.get('side') == 'buy' for e in events) <= 6
        if self.arrival:
            assert not events and not intel and not plan
            self.stats['transit'] += 1
            return
        s = self.stats
        for item in self.pending:
            k = item['target']
            if k not in book:
                s['missing_arrival'] += 1
            elif book[k][1] < item['count']:
                s['short_arrival'] += 1
            if k in touched and touched[k] != self.name:
                s['prior_other_reduction'] += 1
        self.pending = []
        valid = {}
        for c, stamp in intel.items():
            if c == self.city:
                assert stamp == ['local', day, day]
                continue
            assert provinces[c] == provinces[self.city]
            if self.player and kind in ('A','C'):
                expected = ['diagnostic', day, day]
                source = known(c)
            else:
                visit, seen = self.visits.get(c, (-1, {}))
                report = max((d-7 for d in weekly if d <= day), default=-1)
                if visit >= report and visit >= 0 and day-visit < 14:
                    expected, source = ['visit', visit, visit], seen
                elif report >= 0 and day-report < 14:
                    expected, source = ['weekly', report, report+7], weekly[report+7]
                else:
                    expected, source = ['unknown', None, None], {}
            assert stamp == expected, (day,self.name,c,stamp,expected)
            valid[c] = source
            s['intel_'+stamp[0]] += 1
        if plan.get('dest'):
            dest = plan['dest']
            assert plan['source'] == intel[dest] and len(plan['cart']) <= 3
            if plan['cart']:
                s['plan_age_sum'] += day-plan['source'][1]
                s['plans'] += 1
            for item in plan['cart']:
                k = item['target']
                assert k.startswith(dest+'/') and k.endswith('/buy') and k.split('/')[2] == item['key'].split('/')[2]
                assert 0 < item['count'] <= valid[dest][k][1]
                eq(item['bid'], valid[dest][k][2])
                self.pending.append(item)
            if not plan['cart'] and plan['score'] == 0:
                s['explore'] += 1
        if not events:
            s['wait'] += 1
            possible = False
            for r in roads:
                if self.city not in (r['from'], r['to']):
                    continue
                d = r['to'] if r['from'] == self.city else r['from']
                if provinces[d] == provinces[self.city]:
                    fee = (2*r['days']+.05*self.used())*COSTS['rank_multipliers'][ranks[d]] + r['toll']
                    possible |= fee <= self.cash
            s['immobile'] += int(not possible)
        for e in events:
            self.event(e)
        self.visits[self.city] = (day, known(self.city))
        if self.arrival:
            assert self.dest == plan['dest']
        s['cargo_days'] += bool(+self.cargo)
        s['idle_cargo_days'] += bool(+self.cargo) and not self.arrival
        s['used_capacity_days'] += self.used()

    def event(self, e):
        global serial, rev
        s, c = self.stats, self.city
        assert e.get('actor', 'YOU') == self.name and e.get('serial',serial) == serial
        assert (e['revision'],e['day'],e['turn'],e['city']) == (rev,day,0,c)
        assert not self.arrival and not e['enroute'] and e['used'] == self.used() and e['cargo'] == +self.cargo
        eq(e['cash'],self.cash)
        serial += 1
        rev += self.player
        if 'dest' in e:
            self.dest = d = e['dest']
            r = next(r for r in roads if r['route_id'] == e['edge'])
            assert {r['from'],r['to']} == {c,d} and provinces[c] == provinces[d] and e['days'] == r['days']
            self.arrival = day+r['days']
            mult = COSTS['rank_multipliers'][ranks[d]]
            fee, tax, toll = 2*r['days']*mult, .05*self.used()*mult, r['toll']
            for k, amount in dict(travel=fee,tax=tax,toll=toll,total=fee+tax+toll).items():
                eq(e[k],amount)
            money['private'][d] += fee
            money['public'][d] += tax+toll
            self.cash -= fee+tax+toll
            s.update(travel=fee,road_tax=tax,toll=toll,departures=1,empty=int(not self.used()),mixed=int(len(+self.cargo)>1))
            return
        key, n, p = e['key'], e['quantity'], e['pid']
        assert key.split('/') == [c,e['purpose'],p,e['side']]
        ident, remaining, price, issued = book[key]
        assert (ident,remaining) == (e['id'],e['remaining']) and 0 < n <= e['limit'] <= remaining
        assert e['scans'] == 1 and 0 < e['days'] <= 366 and sizes[p] == e['size']
        times['trade'].append(e['usec'])
        s['projections'] += e['scans']
        s['virtual_days'] += e['days']
        eq(price,e['price'])
        gross = n*price
        eq(gross,e['gross'])
        assert e['registered'] == (p in stock[c])
        row = stock[c].setdefault(p,[0,{},0,0])
        purpose = e['purpose']
        if e['side'] == 'sell':
            assert purpose == 'free' and row[0]+1e-8 >= n and self.cash >= gross
            eq(e['tax'],0)
            eq(e['balance'],self.cash)
            assert e['payer'] == ['player' if self.player else 'npc',self.name,'']
            self.lots[p].append([c,n,price,day])
            self.cash -= gross
            self.cargo[p] += n
            money['private'][c] += gross
            row[0] -= n
            row[3] -= n
            s.update(purchases=1,bought_units=n,paid=gross)
        else:
            assert n <= self.cargo[p]
            account = 'public' if purpose == 'public' else 'private'
            tax = gross*.03*(1+.02*(ranks[c]-5))
            eq(tax,e['tax'])
            eq(money[account][c],e['balance'])
            assert money[account][c] >= gross and e['payer'][:2] == ['city_'+account,c]
            money[account][c] -= gross
            money['public'][c] += tax
            self.cash += gross-tax
            self.cargo[p] -= n
            row[1][purpose] = row[1].get(purpose,0)+n
            row[3] += n
            left = n
            for part in e['fifo']:
                origin, count, cost, when = self.lots[p][0]
                take = min(left,count)
                assert (part['city'],part['day'],part['quantity']) == (origin,when,take)
                eq(cost,part['cost'])
                s['cogs'] += take*cost
                s['outside_units'] += take*(provinces[origin]!=provinces[c])
                self.lots[p][0][1] -= take
                if count == take:
                    self.lots[p].pop(0)
                left -= take
            assert left == 0
            s.update(sales=1,sold_units=n,gross=gross,sale_tax=tax)
            city_totals[c,p]['delivery_'+purpose] += n
        eq(e['after'][0],row[0])
        assert row[1].keys() == e['after'][1].keys() and self.used() <= self.cap
        for b,v in row[1].items():
            eq(e['after'][1][b],v)
        assert key in e['changes']
        for k,(old,filled,wish,rest,raw) in e['changes'].items():
            assert book[k][1] == old and filled == (n if k == key else 0)
            assert 0 <= rest == min(old-filled,wish) < old
            s['indirect_reductions'] += rest < old-filled
            s['same_day_overlap'] += k in touched and touched[k] != self.name
            touched[k] = self.name
            if rest:
                book[k][1] = rest
            else:
                del book[k]


def world_stock(state):
    totals = Counter()
    for items in state['stock'].values():
        for p, values in items.items():
            totals[p] += physical(values)
    for a in [state['player'], *state['fleet']]:
        totals.update(a['cargo'])
        for j in a.get('carrier_job',{}).get('jobs',[]):
            totals[j['pid']] += j['quantity']
    if "background" in state:
        for j in state["background"][2].values():
            totals[j["pid"]] += j["quantity"]
    return totals


def reconcile(state):
    actual = state['funds']
    assert actual.keys() == money.keys() and not actual['treasury']
    eq(actors['YOU'].cash,actual['player'])
    actors['YOU'].check(state['player'],state.get('lots'))
    assert [r['id'] for r in state.get('fleet',[])] == list(actors)[1:]
    for npc in state.get('fleet',[]):
        actors[npc['id']].check(npc,state['npc_lots'].get(npc['id']))
    total = receipt_check(state) + sum(a.cash for a in actors.values())
    for pocket in ['public','private']:
        assert actual[pocket].keys() == ranks.keys()
        for c,v in actual[pocket].items():
            assert v >= 0
            eq(v,money[pocket][c])
            total += v
    eq(total,92900+200*(len(actors)-1))
    assert state['revision'] == rev and state.get('serial',serial) == serial


# Custody is counted exactly once in transit. Receipt IDs are claims, not stock.
pending = {}
completed = set()
next_job = next_trip = 1
cities = defaultdict(Counter)
history = defaultdict(list)
last = {}
areas = {}
for name in carriers:
    distance = {homes[name]: 0}
    for depth in range(3):
        for r in roads:
            u,v = r['from'],r['to']
            for src,dst in [(u,v),(v,u)]:
                if distance.get(src) == depth:
                    distance.setdefault(dst,depth+1)
    areas[name] = distance
    for city, depth in distance.items():
        cities[city]['outer' if depth==3 else 'core'] += 1
assert len(cities)==24 and sum(v['core']==1 for v in cities.values())==8


def changes(e, fills):
    assert fills.keys() <= e['changes'].keys()
    for k,(old,filled,wish,rest,raw) in e['changes'].items():
        assert book[k][1] == old and filled == fills.get(k,0)
        assert 0 <= rest == min(old-filled,wish) < old
        touched[k] = e['actor']
        if rest:
            book[k][1] = rest
        else:
            del book[k]


def capture(a):
    a.visits[a.city] = (day,known(a.city))


def receipt_check(record):
    receipts = record.get('receipts',{})
    live = {v['id']:v['carrier_job'] for v in record['fleet'] if 'carrier_job' in v}
    assert live == pending
    locked = 0
    ids = set()
    for name,t in live.items():
        assert t['eta'] > day
        for j in t['jobs']:
            i = j['job_id']
            assert i not in completed and i not in ids
            ids.add(i)
            assert receipts[str(i)] == dict(id=i,city=t['dest'],key=j['buy'],buy_id=j['buy_id'],
                purpose=j['purpose'],pid=j['pid'],eta=t['eta'],remaining=j['quantity'],state='reserved')
            eq(j['goods'],j['reserved_goods'])
            eq(j['reward'],j['reserved_reward'])
            locked += j['goods'] + j['reward']
    if "background" in record:
        assert record["background"][2] == background
    for key,j in background.items():
        i = j['job_id']
        assert key == str(i) and i not in completed and i not in ids and j['eta'] > day
        ids.add(i)
        assert receipts[key] == dict(id=i,city=j['dest'],key=j['buy'],buy_id=j['buy_id'],
            purpose=j['purpose'],pid=j['pid'],eta=j['eta'],remaining=j['quantity'],state='reserved')
        locked += j['goods']
    assert len(ids) == len(receipts)
    return locked


def unload(e):
    global serial
    name = e['actor']
    t = pending.pop(name)
    assert e['delivery'] and t['eta']==day==e['day'] and e['scans']==int(bool(t['jobs']))
    d = t['dest']
    assert actors[name].city == d
    original = deepcopy(t)
    for j in original['jobs']:
        j['reserved_goods'] = j['reserved_reward'] = 0
    assert original == e['trip']
    for j in t['jobs']:
        assert j['job_id'] not in completed
        completed.add(j['job_id'])
        actors[name].cash += j['reward']
        actors[name].stats['reward'] += j['reward']
        money['private'][t['src']] += j['goods']
        cities[d]['units_delivered'] += j['quantity']
        cities[d]['last_delivery'] = day
        city_totals[d,j['pid']]['in_'+j['purpose']] += j['quantity']
    changes(e,{})
    serial += 1


def freight(a,events,entry):
    global serial,next_job,next_trip
    name,c,s = a.name,a.city,a.stats
    plan = entry.get('plan',{})
    if a.arrival:
        assert not events and entry['reason']=='transit' and not entry['intel']
        s['transit'] += 1
        return
    cities[c]['present_days_actors'] += 1
    assert len(events)<=1
    valid = {}
    for dest,stamp in entry['intel'].items():
        visit,seen = a.visits.get(dest,(-1,{}))
        report = max((d-7 for d in weekly if d<=day),default=-1)
        if visit>=report and visit>=0 and day-visit<14:
            expected,source = ['visit',visit,visit],seen
        elif report>=0 and day-report<14:
            expected,source = ['weekly',report,report+7],weekly[report+7]
        else:
            expected,source = ['unknown',None,None],{}
        assert stamp==expected,(day,name,dest,stamp,expected)
        valid[dest] = source
        s['intel_'+stamp[0]] += 1
    s.update({'excluded_'+k:v for k,v in plan.get('excluded',{}).items()})
    for k,why in entry['rejected']:
        s['reject_'+why] += 1
    cart = plan.get('cart',[])
    if cart:
        s['queries'] += 1
    assert len({j['pid'] for j in cart})==len(cart)
    estimate = reward_total = load = 0
    for line in cart:
        b = valid[plan['dest']][line['buy']]
        sell = book[line['sell']]
        assert line['buy_id']==b[0] and line['buy_day']==b[3] and line['sell_id']==sell[0]
        assert 0 < line['quantity'] <= min(sell[1],b[1])
        eq(line['ask'],sell[2])
        eq(line['bid'],b[2])
        p = line['pid']
        n = line['quantity']
        load += n*sizes[p]
        destination = plan['dest']
        duration = next(r['days'] for r in roads if {c,destination}=={r['from'],r['to']})
        age = entry['intel'][destination][1]-b[3]
        urgent = p in fresh or line['purpose']=='household' or line['purpose'].startswith('industry:')
        estimate += n*(1+.25*min(age,14)/14+.25*urgent)/duration
        reward_total += 3+.25*n*sizes[p]*duration
    if cart:
        assert load<=30
        d=plan['dest']
        route=next(r for r in roads if {c,d}=={r['from'],r['to']})
        cost=(2*duration+.05*load)*COSTS['rank_multipliers'][ranks[d]]+route['toll']
        estimate *= 1+.5*(reward_total-cost)/max(1,cost,reward_total)
        estimate *= 1.2 if areas[name][d]<3 else 1
        gap=day-a.visits.get(d,(day-14,))[0]
        eq(plan['score'],estimate*(1+.2*min(gap,14)/14))
    if not events:
        assert entry['reason'] in ('declined','wait')
        s[entry['reason']] += 1
        capture(a)
        return
    e, = events
    t = e['trip']
    d = t['dest']
    fare = t['fare']
    assert name not in pending and not e['delivery'] and name==t['actor'] and t['serial']==serial
    assert plan['dest']==d and c==t['src'] and day==e['day']==t['departure_day']
    assert areas[name][c] <= 3 and areas[name][d] <= 3 and min(areas[name][c],areas[name][d]) < 3
    assert next_trip==t['movement_id']
    next_trip += 1
    r = next(r for r in roads if r['route_id']==fare['edge'])
    assert {c,d}=={r['from'],r['to']} and r['days']==fare['days'] and t['eta']==day+r['days']
    assert bool(cart)==bool(t['jobs']) and e['scans']==2*bool(cart)
    units = 0
    fills = {}
    for j in t['jobs']:
        p,n = j['pid'],j['quantity']
        line = next(x for x in cart if x['pid']==p)
        assert j['job_id']==next_job and j['movement_id']==t['movement_id']
        next_job += 1
        assert j['actor']==name and j['eta']==t['eta'] and j['src']==c and j['dest']==d
        assert type(n)==int and 0<n<=line['quantity'] and sizes[p]==j['size']
        units += sizes[p]*n
        for side in ('sell','buy'):
            k = j[side]
            assert k==line[side] and k not in fills and book[k][0]==j[side+'_id']==line[side+'_id']
            assert book[k][1]>=n and j[side+'_day']==book[k][3]
            fills[k]=n
        assert j['buy']=='/'.join((d,j['purpose'],p,'buy')) and j['sell']==c+'/free/'+p+'/sell'
        eq(j['ask'],book[j['sell']][2])
        eq(j['bid'],min(book[j['buy']][2],line['bid']))
        g,reward=n*j['ask'],3+.25*n*sizes[p]*r['days']
        eq(j['goods'],g)
        eq(j['reward'],reward)
        pocket = 'public' if j['purpose']=='public' else 'private'
        buyer=['city_'+pocket,d,'funds' if pocket=='public' else '']
        assert j['payer']==buyer and g<=n*j['bid']+1e-8
        # Independently enumerate both origins under the opening shared budget.
        alternatives = []
        for q in range(1,min(line['quantity'],book[j['buy']][1],book[j['sell']][1])+1):
            cost = j['ask']*q
            fee = 3+.25*q*sizes[p]*r['days']
            b = money[pocket][d]
            source = money['private'][c]
            if cost+fee<=min(b,q*j['bid'])+1e-9:
                alternatives.append((q,(b-cost-fee)/effective[d],True))
            if cost<=min(b,q*j['bid'])+1e-9 and cost>fee and fee<=source+1e-9:
                alternatives.append((q,(source-fee)/effective[c],False))
        best=max(alternatives)
        assert best[0]==n and best[2]==(j['origin']=='buy'), (day,j,best,b,source,line,book[j['buy']],book[j['sell']])
        money[pocket][d] -= g
        if j['origin']=='buy':
            assert j['reward_payer']==buyer
            money[pocket][d] -= reward
        else:
            assert j['origin']=='sell' and j['reward_payer']==['city_private',c,'']
            money['private'][c] -= reward
        assert min(money[pocket][d],money['private'][c])>=-1e-8
        st = stock[c][p]
        st[0]-=n
        st[3]-=n
        assert st[0]>=-1e-8
        s[j['origin']+'_jobs']+=1
        cities[c]['loaded_units']+=n
    assert units==t['load_used']<=30
    mult=COSTS['rank_multipliers'][ranks[d]]
    fee,tax,toll = 2*r['days']*mult,.05*units*mult,r['toll']
    for key,v in dict(travel=fee,tax=tax,toll=toll,total=fee+tax+toll).items():
        eq(v,fare[key])
    assert a.cash>=fare['total']-1e-8
    money['private'][d]+=fee
    money['public'][d]+=tax+toll
    a.cash-=fare['total']
    a.dest,a.arrival=d,t['eta']
    s.update(travel=fee,road_tax=tax,toll=toll,departures=1,empty=int(not units),mixed=int(len(t['jobs'])>1),
        jobs=len(t['jobs']),capacity_days=30*r['days'],load_days=units*r['days'],
        outer=int(areas[name][d]==3),returns=int(areas[name][c]==3))
    changes(e,fills)
    capture(a)
    pending[name]=t
    serial+=1


background = {}
ticks = Counter()
bg_counts = Counter()


def expected_shipments(lanes, available):
    """Enumerate using only live order remainders, opening cash and road slots."""
    limits = {k:v[1] for k,v in book.items()}
    cash = deepcopy(money)
    remaining = available.copy()
    eligible = []
    for buy,(ident,count,bid,issued) in book.items():
        d,purpose,p,side = buy.split('/')
        if side != 'buy':
            continue
        for k in remaining:
            r = lanes[k]
            if d not in (r['from'],r['to']):
                continue
            c = r['to'] if d == r['from'] else r['from']
            sell = c+'/free/'+p+'/sell'
            if sell not in book or book[sell][2] > bid:
                continue
            pocket = 'public' if purpose=='public' else 'private'
            eligible.append((issued,ident,c,k,sell,buy,pocket,d))
    result = Counter()
    while True:
        options = [(-limits[b],date,i,c,k,s,b,account,d)
                   for date,i,c,k,s,b,account,d in eligible
                   if remaining[k] and limits[s] and limits[b] and cash[account][d] >= book[s][2]]
        if not options:
            return list(result.items())
        _,_,_,_,k,s,b,account,d = min(options)
        remaining[k] -= 1
        limits[s] -= 1
        limits[b] -= 1
        cash[account][d] -= book[s][2]
        result[k,s,b] += 1


def background_step(record):
    global serial, next_job
    shipment, arrival, live = record['background']
    assert shipment['day'] == day and arrival['day'] == day+1
    slots = {}
    lanes = {}
    for r in roads:
        k = r['route_id']
        if shock and k=='RT01' and 134 <= day < 144:
            continue
        lanes[k] = r
        quota,ticks[k] = divmod(ticks[k]+factor*(effective[r['from']]+effective[r['to']]),80)
        if quota:
            slots[k] = quota
    assert shipment['ticks'] == ticks and slots == shipment['slots']
    assert expected_shipments(lanes, slots) == [
        ((j['route'], j['sell'], j['buy']), j['quantity']) for j in shipment['jobs']], day
    bg_counts['slots'] += sum(slots.values())
    fills = Counter()
    for j in shipment['jobs']:
        c,d,p,n,k = (j[x] for x in ('src','dest','pid','quantity','route'))
        r = lanes[k]
        assert {c,d} == {r['from'],r['to']} and j['eta'] == day+r['days']
        assert j['departure_day'] == day and j['state'] == 'transit'
        assert type(n) is int and 0 < n <= slots[k]
        slots[k] -= n
        assert j['job_id'] == next_job
        background[str(next_job)] = j
        next_job += 1
        b,s = j['buy'],j['sell']
        assert b.split('/') == [d,j['purpose'],p,'buy'] and s.split('/') == [c,'free',p,'sell']
        assert book[b][0] == j['buy_id'] and book[s][0] == j['sell_id']
        assert book[s][2] == j['ask'] <= book[b][2] and j['issued'] == book[b][3]
        fills[b] += n
        fills[s] += n
        assert fills[b] <= book[b][1] and fills[s] <= book[s][1]
        pocket = 'public' if j['purpose']=='public' else 'private'
        assert j['payer'] == ['city_'+pocket,d,'funds' if pocket=='public' else '']
        g = j['ask']*n
        eq(g,j['reserved_goods'])
        eq(g,j['goods'])
        money[pocket][d] -= g
        assert money[pocket][d] >= -1e-8
        st = stock[c][p]
        st[0] -= n
        st[3] -= n
        assert st[0] >= -1e-8
        bg_counts['shipped'] += n
    assert slots == shipment['unused']
    changes(dict(shipment,actor='background'),fills)
    serial += bool(fills)
    due = [j for j in background.values() if j['eta']==day+1]
    assert due == arrival['jobs']
    serial += bool(due)
    for j in due:
        i = j['job_id']
        del background[str(i)]
        assert i not in completed
        completed.add(i)
        money['private'][j['src']] += j['goods']
        bg_counts['delivered'] += j['quantity']
    assert live == background
    return due


with path.open() as file:
    records = map(json.loads,file)
    h = next(records)
    shock = bool(h.get('shock'))
    kind = h['mode']
    assert h['seed'] == 40401 and kind in ('C','D','full','off')
    competition = True
    assert h['schema'] == 3
    scale = h.get('scale')
    if scale is not None or 'scale_hash' in h:
        assert scale in ('0.025','0.05','off') and h['scale_hash']==hashlib.sha256(scale.encode()).hexdigest()
    factor = 1 if scale == '0.025' else 2
    day = 119
    base = h['initial']
    assert base['day'] == day
    actors = {id:Actor(id) for id in homes if competition or id == 'YOU'}
    money = deepcopy(base['funds'])
    stock,book = base['stock'],base['book']
    reconcile(base)
    expected_world = world_stock(base)
    digests.append(h.get('digest'))
    end = 129 if kind in ('full','off') else 239
    if len(sys.argv) > 3:
        end = 119 + int(sys.argv[3])
    while day < end:
        row = next(records)
        if kind in ('C','D'):
            actors['YOU'].act(row['events'],row['intel'],row['plan'],'player')
        if scale is not None:
            assert ('background' in row) == (scale != 'off')
        incoming = background_step(row) if 'background' in row else []
        day += 1
        assert row['day'] == day
        due = sorted(n for n,t in pending.items() if t['eta']==day)
        assert due == [e['actor'] for e in row['arrivals']]
        for a in actors.values():
            a.arrive()
        drops = Counter()
        for j in incoming:
            drops[j['dest'],j['pid']] += j['quantity']
            assert row['morning']['stock'][j['dest']][j['pid']][1][j['purpose']] >= j['quantity']-1e-7
        for name in due:
            for job in pending[name]['jobs']:
                drops[job['dest'],job['pid']] += job['quantity']
        for name in carriers:
            if not actors[name].arrival:
                c = actors[name].city
                if name in due or day==120:
                    history[c].append(day)
                    cities[c]['visits'] += 1
        morning = row.get('morning',row)
        for t in row['arrivals']:
            for j in t['trip']['jobs']:
                entry = morning['stock'][j['dest']][j['pid']]
                assert entry[1].get(j['purpose'],0) >= j['quantity']-1e-7
        assert ranks.keys() == stock.keys() == row['flows'].keys() == morning['stock'].keys()
        for city,items in stock.items():
            assert items.keys() == row['flows'][city].keys() <= morning['stock'][city].keys()
            for p,old in items.items():
                flow = row['flows'][city][p]
                assert flow['incoming'] == 0 and min(flow.values()) >= 0
                expected_world[p] += sum(flow[k] for k in CREATED)-sum(flow[k] for k in CONSUMED)
                eq(old[3],flow['opening'])
                eq(old[3]+sum(flow[k] for k in CREATED)-sum(flow[k] for k in CONSUMED),flow['closing'])
                eq(physical(morning['stock'][city][p]),flow['closing']+drops[city,p])
                city_totals[city,p].update(output=flow['processing_output'],inputs=flow['processing_input'])
            for p in morning['stock'][city].keys()-items.keys():
                assert drops[city,p]>0
                eq(physical(morning['stock'][city][p]),drops[city,p])
        stock = morning['stock']
        previous,book = book,row['before_delivery']
        assert len(set(v[0] for v in book.values())) == len(book)
        for k,(ident,qty,price,issued) in book.items():
            assert price > 0 and qty > 0 and 119 <= issued <= day
            if k in previous:
                assert (ident,issued) == (previous[k][0],previous[k][3])
            else:
                assert issued == day
            c,b,p,side = k.split('/')
            if side == 'sell':
                free,assigned,protection,physical_qty = stock[c][p]
                assert free+1e-7 >= qty
            city_totals[c,p][side+'_units_days'] += qty
        for e in row['arrivals']:
            unload(e)
        assert book == morning['book']
        for c in ranks:
            if known(c) and day not in history[c]:
                cities[c]['open_no_visit_days']+=1
        touched.clear()
        if (day-1)%7 == 0:
            weekly[day+7] = {k:tuple(v) for k,v in book.items()}
        if competition:
            order = list(actors)[1:]
            i = (day-120)%9
            order = order[i:]+order[:i]
            assert [d['actor'] for d in row['decisions']] == order
            for pos,entry in enumerate(row['decisions']):
                id = entry['actor']
                a = actors[id]
                events = [e for e in row['npc'] if e['actor']==id]
                times['action'].append(entry['usec'])
                a.stats.update(rejected=len(entry['rejected']),reduced=len(entry['reduced']),
                               no_buyer=entry['no_buyer'],denied=entry['reason']=='departure_denied')
                a.stats['position_'+str(pos+1)] += 1
                if id in carriers:
                    freight(a,events,entry)
                else:
                    a.act(events,entry['intel'],entry.get('plan',{}),entry['reason'])
            assert book == row['book'] and stock.keys() == row['stock'].keys()
            for c,items in stock.items():
                assert items.keys() == row['stock'][c].keys()
                for p,v in items.items():
                    after = row['stock'][c][p]
                    eq(v[3],physical(after))
                    eq(v[0],after[0])
                    assert v[1].keys() == after[1].keys()
                    for b,qty in v[1].items():
                        eq(qty,after[1][b])
            stock = row['stock']
            digests.append(row['digest'])
        serial += 1
        rev += 1
        reconcile(row)
        actual_world = world_stock(row)
        for p in actual_world.keys()|expected_world.keys():
            eq(expected_world[p],actual_world[p])
        for key,(_,units,_,_) in row['book'].items():
            c,b,p,side = key.split('/')
            if side=='sell':
                free,_,protection,_ = row['stock'][c][p]
                assert units <= free-protection+1e-7
        assert len(row['projection']) == 24 and max(row['projection'].values()) <= 366
        times['day'].append(row['usec'])
    footer = next(records)
    assert footer['complete'] and footer['day']==end and footer['rng']==197902706 and next(records,None) is None

assert next_job-1 == len(completed)+len(row['receipts'])
for c in ranks:
    dates=[119]+history[c]+[end]
    cities[c]['max_gap']=max(b-a for a,b in zip(dates,dates[1:]))
    cities[c]['last_visit']=max(history[c], default=0)
summary = {k:h[k] for k in ('source','engine','schema','geo','settings','seed','mode')}
if bg_counts:
    summary['background'] = bg_counts
    print(bg_counts)
summary.update(cities=cities,jobs=next_job-1,delivered=len(completed),pending=receipt_check(row),days=end-119, rng=footer['rng'], residual=peak, actors={k:a.stats for k,a in actors.items()},
               times_us={k:[len(v),median(v),max(v)] for k,v in times.items()}, bytes=path.stat().st_size,
               sha256=hashlib.sha256(path.read_bytes()).hexdigest(), check_seconds=round(perf_counter()-start,3),
               state_hash=hashlib.sha256(json.dumps(digests).encode()).hexdigest())
(out/(path.stem+'.json')).write_text(json.dumps(summary,indent=2)+'\n')
with (out/(path.stem+'.csv')).open('w') as file:
    writer = csv.writer(file,lineterminator='\n')
    writer.writerow(['mode','city','product','measure','amount'])
    for (city,p),counts in sorted(city_totals.items()):
        for name,value in sorted(counts.items()):
            if value:
                writer.writerow([kind,city,p,name,round(value,8)])
print(kind,peak,summary['times_us'],summary['state_hash'])
