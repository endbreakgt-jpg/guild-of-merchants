"""Reconstruct both allocation passes from the preceding close, never morning quotes."""
from collections import Counter, defaultdict
from functools import lru_cache
import math

from gom_c02c_mr5b2e1a5a_infra_audit import goods, sizes, route, eq

IRON = 'RE0016/industry:RE0016:IRON/PR053/buy'
paths = lru_cache(None)(route)


def resets(prev):
    keys = {j['buy'] for j in prev.get('received', {}).get('jobs', [])}
    keys.update(j['buy'] for e in prev.get('arrivals', []) for j in e['trip']['jobs'])
    keys.update(e['key'] for e in prev.get('npc', []) if e.get('side') == 'buy')
    keys.update(j['buy'] for j in prev['contracts'].values() if j.get('delivered') == prev['day'])
    return keys


def exclude(cost, bid, cash, ticks, required, held):
    return [k for k, flag in [('price', cost > bid), ('funds', cash < cost),
                              ('capacity', ticks < required), ('hold', held)] if flag]


def replay(prev, s, ages, charged, after, held, tag, out):
    book = prev['book']
    reset = resets(prev)
    left, sellers, buyers, cash = {}, defaultdict(list), [], {}
    skipped = Counter()
    limits = {}
    for key, (_, qty, price, issued) in book.items():
        city, purpose, pid, side = key.split('/')
        if pid not in goods:
            continue
        left[key] = qty
        if side == 'buy':
            buyers.append(key)
            acct = ('public' if purpose=='public' else 'private', city)
            cash[acct] = prev['funds'][acct[0]][city]
        elif purpose == 'free':
            free, _, protection, _ = prev['stock'][city][pid]
            limit = math.floor(max(0, free-protection))
            limits[key] = (free, protection, limit)
            sellers[pid].append(key)
            if not limit:
                skipped['protection'] += 1
            left[key] = min(qty, limit)
    ages = {k:0 if k in reset else ages.get(k,-1)+1 for k in buyers}
    options, trace = [], {}
    for buy in buyers:
        dest, purpose, pid, _ = buy.split('/')
        bid_id, need, bid, _ = book[buy]
        acct = ('public' if purpose=='public' else 'private', dest)
        if not any(left[k] for k in sellers[pid]):
            skipped['supply'] += 1
        for sell in sellers[pid]:
            src = sell[:6]
            sid, offered, ask, _ = book[sell]
            info = {}
            if buy == IRON:
                free, protected, limit = limits[sell]
                info.update(tag, src=src, buy_id=bid_id, need=need, sell_id=sid, offered=offered,
                            free=free, protected=protected, limit=limit, net_sell=left[sell],
                            ask=ask, bid=bid, cash=cash[acct], status='candidate', accepted=0)
                trace[sell] = info
            if not left[sell] or src == dest:
                info['status'] = 'protection' if not left[sell] else 'local'
                continue
            path = paths(src,dest)
            edge = path['edges'][0]
            size = sizes[pid]
            fee = .05*size*math.sqrt(path['days'])
            cost = ask+fee
            reasons = exclude(cost,bid,cash[acct],after[edge],8*size,edge in held)
            if info:
                info.update(path=' '.join(path['edges']), edge=edge, fee=fee, margin=bid-cost,
                            charged=charged[edge], after_relay=after[edge], hold=int(edge in held),
                            simultaneous=' '.join(reasons))
            if reasons:
                info['status'] = reasons[0]
                skipped['capacity' if reasons[0]=='hold' else reasons[0]] += 1
                continue
            score = (bid-ask-fee)/max(ask,1e-9)+.01*min(20,ages[buy])
            options.append(((-score,-need,path['days'],bid_id,sid),buy,sell,acct,edge,size,cost))
    assert skipped == Counter(s['skipped']), (tag,skipped,s['skipped'])
    assert len(options) == s['candidates'], tag
    ordered = sorted(options)
    observed = [(j['buy'],j['sell']) for j in s['jobs']]
    original = left.copy(), cash.copy()
    for attempt in range(2):
        if attempt:
            # JSON.stringify can round distinct engine bids to the same decimal.
            # Constrain only indistinguishable scores by the observed issue order.
            left, cash = original
            for record in trace.values():
                record['accepted'] = 0
            groups = []
            for candidate in ordered:
                if not groups or abs(groups[-1][0][0][0]-candidate[0][0])>1e-12:
                    groups.append([])
                groups[-1].append(candidate)
            def position(item):
                key = item[1:3]
                return observed.index(key) if key in observed else len(observed)
            ordered = [v for group in groups for v in sorted(group,key=position)]
        first, picks, competitors = set(), Counter(), []
        remaining = after.copy()
        for turn in (1,2):
            for rank,(order,buy,sell,acct,edge,size,cost) in enumerate(ordered,1):
                qty = min(left[buy],left[sell],remaining[edge]//(8*size),math.floor(cash[acct]/cost))
                reasons = [k for k,flag in [('sell',not left[sell]),('buy',not left[buy]),
                                             ('funds',cash[acct]<cost),('capacity',remaining[edge]<8*size)] if flag]
                if turn == 1:
                    if buy in first:
                        reasons = ['first_pass_filled']
                        qty = 0
                    elif qty:
                        qty = 1
                        first.add(buy)
                if buy == IRON:
                    info = trace[sell]
                    info.update(rank=rank, score=-order[0])
                    info['accepted'] += qty
                    info['status'] = 'selected' if info['accepted'] else 'competition'
                    prefix = 'p'+str(turn)+'_'
                    for key,value in dict(ticks=remaining[edge], buy=left[buy], sell=left[sell],
                                          cash=cash[acct], qty=qty, blocked=' '.join(reasons),
                                          prior=' '.join(item for e,a,k,item in competitors
                                                         if edge==e or acct==a or k==sell)).items():
                        info[prefix+key] = value
                if qty:
                    left[buy] -= qty
                    left[sell] -= qty
                    cash[acct] -= qty*cost
                    remaining[edge] -= qty*size*8
                    picks[buy,sell] += qty
                    competitors.append((edge,acct,sell,f'{turn}/{rank}/{book[buy][0]}/{book[sell][0]}/{qty}'))
        expected = [(b,k) for (b,k),n in picks.items() for _ in range(n)]
        if expected == observed:
            break
    if attempt:
        out['rounded'].append(tag)
    assert expected == [(j['buy'],j['sell']) for j in s['jobs']], tag
    assert dict(remaining)==s['ticks']
    scores = {(b,k):-v[0] for v,b,k,*_ in options}
    for j in s['jobs']:
        eq(scores[j['buy'],j['sell']],j['score'])
    assert len(trace)==(len(sellers['PR053']) if IRON in book else 0)
    out['pairs'].extend(trace.values())
    return ages, dict(bid=int(IRON in book), bid_id=book[IRON][0] if IRON in book else None,
                      pairs=len(trace), no_supply=int(IRON in book and not any(left0['net_sell'] for left0 in trace.values())),
                      iron_sent=sum(v['accepted'] for v in trace.values()))
