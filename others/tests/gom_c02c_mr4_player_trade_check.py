"""Independent MR4 transfer replay. Run with asserts enabled."""
import csv
import hashlib
import json
import statistics
import sys
from collections import Counter, defaultdict
from pathlib import Path
from time import perf_counter
from gom_c02c_mr3_regional_price_check import market_geography, Definition, COSTS, CREATED, CONSUMED

start = perf_counter()
path, out = map(Path, sys.argv[1:3])
ranks, provinces, roads = market_geography()
sizes = {k: int(v['carry_size']) for k, v in Definition().products.items()}
s = Counter()
chain = defaultdict(Counter)
actions = Counter()
visits = {}
seen = {}
weekly = {}
lots = defaultdict(list)
cargo = Counter()
timings = []
daily = []
peak = 0
arrival = 0
city = "RE0001"
target = None
pending = []


def eq(a, b):
    global peak
    peak = max(peak, abs(a-b))
    assert abs(a-b) < 1e-6, (day, a, b)


def total(row):
    f, assigned, protect, qty = row
    assert min(f, protect, qty, *assigned.values()) >= 0 and protect <= f + 1e-8
    eq(f + sum(assigned.values()), qty)
    return qty


def check_funds(actual):
    assert actual.keys() == money.keys() and not actual['treasury']
    eq(actual['player'], money['player'])
    amount = actual['player']
    for k in ['public', 'private']:
        assert actual[k].keys() == ranks.keys()
        for c, v in actual[k].items():
            eq(v, money[k][c])
            assert v >= 0
            amount += v
    eq(amount, 92900)


def loaded():
    return sum(sizes[p]*n for p, n in cargo.items())


def audit_event(e):
    global arrival, target, rev
    assert e['revision'] == rev and e['day'] == day and e['turn'] == 0 and e['city'] == city
    assert not e['enroute'] and not arrival and e['used'] == loaded() <= 40 and e['cargo'] == +cargo
    eq(e['cash'], money['player'])
    rev += 1
    if 'dest' in e:
        target = e['dest']
        assert provinces[target] == 'Pilton'
        road = next(r for r in roads if r['route_id'] == e['edge'])
        assert {road['from'], road['to']} == {city, target} and e['days'] == road['days']
        arrival = day + road['days']
        mult = COSTS['rank_multipliers'][ranks[target]]
        fee = road['days'] * 2 * mult
        tax = .05 * loaded() * mult
        toll = road['toll']
        for key, value in [('travel', fee), ('toll', toll), ('tax', tax), ('total', fee+tax+toll)]:
            eq(e[key], value)
        money['private'][target] += fee
        money['public'][target] += tax + toll
        money['player'] -= fee + tax + toll
        s.update(dict(travel=fee, road_tax=tax, toll=toll, departures=1, empty=int(not loaded())))
        actions[city + '>' + target] += 1
        return
    p, key, n = e['pid'], e['key'], e['quantity']
    c, purpose, product, side = key.split('/')
    assert (c, product, purpose, side) == (city, p, e['purpose'], e['side'])
    ident, rem, price, issued = book[key]
    assert ident == e['id'] and rem == e['remaining'] and 0 < n <= e['limit'] <= rem
    assert e['scans'] == 1 and 0 < e['days'] <= 366
    timings.append(e['usec'])
    eq(price, e['price'])
    gross = price*n
    eq(gross, e['gross'])
    assert e['registered'] == (p in stock[c])
    row = stock[c].setdefault(p, [0, {}, 0, 0])
    if side == "sell":
        assert purpose == 'free' and row[0] - row[2] + 1e-8 >= n and money['player'] + 1e-8 >= gross
        row[0] -= n
        row[3] -= n
        cargo[p] += n
        lots[p].append([c, n, price, day])
        money['player'] -= gross
        money['private'][c] += gross
        s.update(dict(purchases=1, paid=gross, bought_units=n))
        chain[p]['purchased'] += n
    else:
        assert n <= cargo[p]
        tax = gross * .03 * (1 + .02 * (ranks[c]-5))
        eq(tax, e['tax'])
        account = 'public' if purpose == 'public' else 'private'
        assert money[account][c] + 1e-8 >= gross
        money[account][c] -= gross
        money['public'][c] += tax
        money['player'] += gross - tax
        row[1][purpose] = row[1].get(purpose, 0) + n
        row[3] += n
        cargo[p] -= n
        count = 0
        for lot in e['fifo']:
            origin, left, cost, issued = lots[p][0]
            assert (origin, issued) == (lot['city'], lot['day'])
            eq(cost, lot['cost'])
            take = lot['quantity']
            assert take == min(n-count, left)
            count += take
            s['cogs'] += cost*take
            if origin == c:
                s['same_city_units'] += take
                s['same_city_margin'] += take * (price-tax/n-cost)
            lots[p][0][1] -= take
            if left == take:
                lots[p].pop(0)
        assert count == n
        s.update(dict(sales=1, gross=gross, sale_tax=tax, sold_units=n, registrations=int(not e['registered'])))
        chain[p]['sold'] += n
        actions[c + '/' + purpose] += n
    eq(e['after'][0], row[0])
    assert e['after'][1].keys() == row[1].keys()
    for b in row[1]:
        eq(e['after'][1][b], row[1][b])
    assert e['after'][2] <= row[0] + 1e-8 and loaded() <= 40
    assert key in e['changes']
    for k, (initial, filled, desired, left, raw) in e['changes'].items():
        assert book[k][1] == initial and filled == (n if k == key else 0)
        assert 0 <= left == min(initial-filled, desired) < initial
        if left < initial-filled:
            s['indirect_reductions'] += 1
            s['indirect_closed'] += left == 0
            if purpose.startswith('industry:') and k.endswith('/buy'):
                s['industry_to_buy'] += 1
        book[k][1] = left
        if not left:
            del book[k]


def arrival_check():
    for item in pending:
        quote = book.get(item["target"])
        if quote is None:
            s["missing_at_arrival"] += 1
        else:
            s["price_changed"] += abs(quote[2] - item["bid"]) > 1e-8
            s["short_at_arrival"] += quote[1] < item["count"]


with path.open() as file:
    records = map(json.loads, file)
    h = next(records)
    assert h["seed"] == 40401 and h["mode"] in ("A", "B")
    base = h["initial"]
    money, stock, book = base['funds'], base['stock'], base['book']
    rev = 0
    assert base['day'] == 119 and money['player'] == 500 and base['player']['cap'] == 40
    for day in range(119, 239):
        row = next(records)
        if not arrival:
            visits[city] = day
        if day >= 120 and (day - 1) % 7 == 0:
            weekly[day] = {k:tuple(v) for k,v in book.items()}
        assert row['day'] == day+1 and len(row['events']) <= 10
        for c, (source, observed, received) in row['intel'].items():
            if c == city:
                assert source == 'local' and observed == day
            elif h['mode'] == 'A':
                assert source == 'diagnostic' and observed == day
            else:
                report = 120 + 7*((day-127)//7) if day >= 127 else -1
                expected = max(report, visits.get(c,-1))
                if expected == -1:
                    assert source == 'unknown' and observed is None
                    continue
                assert observed == expected
                assert received == (observed+7 if source == 'weekly' else observed)
                assert source == ('visit' if visits.get(c,-1) == expected else 'weekly')
            s['intel_'+source] += 1
        if not row['events'] and not arrival:
            s['wait'] += 1
        if row['plan']:
            plan = row['plan']
            assert row['intel'][plan['dest']] == plan['source']
            pending = plan['cart']
            src, when, _ = plan['source']
            if pending:
                quotes = book if src == 'diagnostic' else (weekly[when] if src == 'weekly' else seen[plan['dest']])
                for item in pending:
                    k = item['target']
                    assert k.startswith(plan['dest']+'/') and k.endswith('/buy')
                    assert k.split('/')[2] == item['key'].split('/')[2]
                    eq(quotes[k][2], item['bid'])
                    assert 0 < item['count'] <= quotes[k][1]
                    eq(book[item['key']][2], item['price'])
                s['planned_not_bought'] += len(pending) - sum(e.get('side')=='sell' for e in row['events'])
            if pending:
                s['mixed'] += len(pending) > 1
                s['planned'] += len(pending)
                s['age_sum'] += day-plan['source'][1]
                s['loaded_plans'] += 1
        for event in row['events']:
            audit_event(event)
        if not arrival or any("dest" in e for e in row["events"]):
            seen[city] = {k:tuple(v) for k,v in book.items() if k.startswith(city+'/')}
        if not arrival and not row['events']:
            s['immobile'] += not any(
                r['days']*2*COSTS['rank_multipliers'][ranks[r["to"] if city==r["from"] else r["from"]]] +
                r['toll'] + .05*loaded()*COSTS['rank_multipliers'][ranks[r["to"] if city==r["from"] else r["from"]]]
                <= money['player'] for r in roads if city in (r['from'],r['to']))
        if arrival == day+1:
            arrival = 0
            city = target
        rev += 1
        assert rev == row['revision']
        player = row['player']
        assert player['city'] == city and player['arrival_day'] == arrival and player['enroute'] == bool(arrival)
        assert player['cargo'] == +cargo
        eq(player['cash'], money['player'])
        check_funds(row['funds'])
        assert stock.keys() == row['stock'].keys() == row['flows'].keys() == ranks.keys()
        for c, items in stock.items():
            assert items.keys() == row['stock'][c].keys() == row['flows'][c].keys()
            for p, old in items.items():
                flow = row['flows'][c][p]
                eq(flow['opening'], old[3])
                assert all(v >= 0 for v in flow.values()) and flow['incoming'] == 0
                eq(old[3] + sum(flow[k] for k in CREATED) - sum(flow[k] for k in CONSUMED), flow['closing'])
                eq(total(row['stock'][c][p]), flow['closing'])
                if provinces[c] == 'Pilton':
                    t = chain[c+'/'+p]
                    t['output'] += flow['processing_output'] + flow['base_output']
                    t['input'] += flow['processing_input']
                    t['household'] += sum(v for k,v in flow.items() if 'normal_used' in k or 'substitute_used' in k)
                    t['operation_days'] += int(flow["processing_output"] > 0)
        stock = row['stock']
        previous = book
        book = row['book']
        assert len(set(v[0] for v in book.values())) == len(book)
        for k, (ident, qty, price, issued) in book.items():
            c, b, p, side = k.split("/")
            assert qty > 0 and price > 0 and 119 <= issued <= day+1
            if k in previous:
                assert (ident, issued) == (previous[k][0], previous[k][3])
            else:
                assert issued == day+1
            if side == 'sell':
                free, owned, protection, physical = stock[c][p]
                assert -1e-7 <= free-protection-qty <= 1+1e-7
            if provinces[c] == 'Pilton':
                chain[c+'/'+p][side] += 1
                chain[c+'/'+p][side+'_qty'] += qty
        if not arrival and pending:
            arrival_check()
            pending = []
        assert len(row['projection']) == 24 and max(row['projection'].values()) <= 366
        daily.append(row['usec'])
    footer = next(records)
    assert footer['complete'] and footer['day']==239 and footer['rng']==197902706 and next(records,None) is None
    eq(footer['cash'], money['player'])
    leftcost = sum(q*cost for queue in lots.values() for c,q,cost,issued in queue)
    assert footer["lots"].keys() == (+cargo).keys()
    for p in +cargo:
        assert sum(r[1] for r in lots[p]) == cargo[p]
        assert [[r['city'],r['quantity'],r['day']] for r in footer['lots'][p]] == [[c,n,d] for c,n,v,d in lots[p]]
    eq(s['paid'], s['cogs']+leftcost)
    s['income'] = s['gross'] - s['sale_tax'] - s['cogs'] - s['travel'] - s['road_tax'] - s['toll']
    eq(s['income'], money['player']-500+leftcost)
    s['cash'] = money['player']
    s['unsold_cost'] = leftcost

out.mkdir(exist_ok=True)
summary = {key:h[key] for key in ['source','engine','mode','schema','geo','meta','settings','seed']}
summary.update(totals=s, actions=actions, cargo=+cargo, max_diff=peak, rng=footer['rng'],
               time_us={k:[statistics.median(v),max(v)] for k,v in [('day',daily),('trade',timings)] if v},
               bytes=path.stat().st_size, sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
               check_seconds=perf_counter()-start)
(out/(h['mode']+'.json')).write_text(json.dumps(summary,indent=2)+'\n')
with (out/(h['mode']+'.csv')).open('w') as f:
    cols=sorted(set().union(*chain.values()))
    writer=csv.writer(f,lineterminator='\n')
    writer.writerow(['city/product or traded product',*cols])
    for addr, data in sorted(chain.items()):
        writer.writerow([addr,*(round(data[k],8) for k in cols)])
print(s)
