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
sizes = {k: int(v['carry_size']) for k, v in Definition().products.items()}
homes = dict(YOU='RE0001', NPC02='RE0002', NPC04='RE0010', NPC06='RE0017')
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
        s['income'] = s['gross']-s['sale_tax']-s['cogs']-s['travel']-s['road_tax']-s['toll']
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


def reconcile(state):
    actual = state['funds']
    assert actual.keys() == money.keys() and not actual['treasury']
    eq(actors['YOU'].cash,actual['player'])
    actors['YOU'].check(state['player'],state.get('lots'))
    assert [r['id'] for r in state.get('fleet',[])] == list(actors)[1:]
    for npc in state.get('fleet',[]):
        actors[npc['id']].check(npc,state['npc_lots'][npc['id']])
    total = sum(a.cash for a in actors.values())
    for pocket in ['public','private']:
        assert actual[pocket].keys() == ranks.keys()
        for c,v in actual[pocket].items():
            assert v >= 0
            eq(v,money[pocket][c])
            total += v
    eq(total,92900+200*(len(actors)-1))
    assert state['revision'] == rev and state.get('serial',serial) == serial


with path.open() as file:
    records = map(json.loads,file)
    h = next(records)
    kind = h['mode']
    assert h['seed'] == 40401 and kind in ('A','B','C','D','full','off')
    competition = kind not in ('A','B')
    assert h['schema'] == 1+competition
    day = 119
    base = h['initial']
    assert base['day'] == day
    actors = {id:Actor(id) for id in homes if competition or id == 'YOU'}
    money = deepcopy(base['funds'])
    stock,book = base['stock'],base['book']
    reconcile(base)
    digests.append(h.get('digest'))
    end = 127 if kind in ('full','off') else 239
    while day < end:
        row = next(records)
        if end == 239:
            actors['YOU'].act(row['events'],row['intel'],row['plan'],'player')
        day += 1
        assert row['day'] == day
        for a in actors.values():
            a.arrive()
        morning = row.get('morning',row)
        assert ranks.keys() == stock.keys() == row['flows'].keys() == morning['stock'].keys()
        for city,items in stock.items():
            assert items.keys() == row['flows'][city].keys() == morning['stock'][city].keys()
            for p,old in items.items():
                flow = row['flows'][city][p]
                assert flow['incoming'] == 0 and min(flow.values()) >= 0
                eq(old[3],flow['opening'])
                eq(old[3]+sum(flow[k] for k in CREATED)-sum(flow[k] for k in CONSUMED),flow['closing'])
                eq(physical(morning['stock'][city][p]),flow['closing'])
                city_totals[city,p].update(output=flow['processing_output'],inputs=flow['processing_input'])
        stock = morning['stock']
        previous,book = book,morning['book']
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
                assert -1e-7 <= free-protection-qty <= 1+1e-7
            city_totals[c,p][side+'_units_days'] += qty
        touched.clear()
        if (day-1)%7 == 0:
            weekly[day+7] = {k:tuple(v) for k,v in book.items()}
        if competition:
            order = list(actors)[1:]
            i = (day-120)%3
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
        assert len(row['projection']) == 24 and max(row['projection'].values()) <= 366
        times['day'].append(row['usec'])
    footer = next(records)
    assert footer['complete'] and footer['day']==end and footer['rng']==197902706 and next(records,None) is None

summary = {k:h[k] for k in ('source','engine','schema','geo','settings','seed','mode')}
summary.update(days=end-119, rng=footer['rng'], residual=peak, actors={k:a.stats for k,a in actors.items()},
               times_us={k:[len(v),median(v),max(v)] for k,v in times.items()}, bytes=path.stat().st_size,
               sha256=hashlib.sha256(path.read_bytes()).hexdigest(), check_seconds=round(perf_counter()-start,3),
               state_hash=hashlib.sha256(json.dumps(digests).encode()).hexdigest())
(out/(kind+'.json')).write_text(json.dumps(summary,indent=2)+'\n')
with (out/(kind+'.csv')).open('w') as file:
    writer = csv.writer(file,lineterminator='\n')
    writer.writerow(['mode','city','product','measure','amount'])
    for (city,p),counts in sorted(city_totals.items()):
        for name,value in sorted(counts.items()):
            if value:
                writer.writerow([kind,city,p,name,round(value,8)])
print(kind,peak,summary['times_us'],summary['state_hash'])
