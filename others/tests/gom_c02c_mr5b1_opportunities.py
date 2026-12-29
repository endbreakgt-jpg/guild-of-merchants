"""Aggregate verified runs. Opportunity estimates never reach any merchant."""
from collections import defaultdict
from gom_c02c_mr3_regional_price_check import COSTS, Definition, market_geography

ranks, provinces, roads = market_geography()
mult = COSTS['rank_multipliers']
sizes = {k:int(v['carry_size']) for k,v in Definition().products.items()}
routes = defaultdict(list)
for road in roads:
    for c,d in [(road['from'],road['to']),(road['to'],road['from'])]:
        routes[c].append((d,road['days'],road['toll']))


def opportunities(book, closed=False):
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
            if closed and {c,d} == {"RE0001","RE0002"}:
                continue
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
