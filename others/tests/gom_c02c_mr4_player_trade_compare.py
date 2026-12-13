"""Ex post diagnostic only. Never called by the trading strategy."""
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path

from gom_c02c_mr3_regional_price_check import Definition, market_geography, COSTS, hash_file

rank, province, roads = market_geography()
size = {k: int(v["carry_size"]) for k,v in Definition().products.items()}
selected = ["RE0002/PR016", "RE0003/PR065", "RE0003/PR006", "RE0003/PR083",
            "RE0003/PR017", "RE0005/PR023", "RE0007/PR027"]
result = {}


def compare(path, mode):
    counts = Counter()
    chain = defaultdict(Counter)
    with path.open() as fp:
        records = map(json.loads, fp)
        header = next(records)
        assert header.get("mode", "isolated") == mode
        for day in range(120, 240):
            row = next(records)
            assert row["day"] == day
            raw = row["offers"] if mode == "isolated" else row["book"]
            buys = defaultdict(list)
            sales = defaultdict(list)
            for key, v in raw.items():
                c, purpose, p, side = key.split("/")
                if province[c] != "Pilton":
                    continue
                counts[side+"_order_days"] += 1
                counts[side+"_quantity"] += v[1]
                if side == "buy":
                    buys[p].append((c,v[1],v[2]))
                else:
                    sales[p].append((c,v[1],v[2]))
            counts['sale_pid_days'] += len(sales)
            for p, demand in buys.items():
                for c, quantity, price in demand:
                    counts['no_other_local_seller'] += not any(src != c for src,_,_ in sales[p])
                    for src, stock, ask in sales[p]:
                        if src == c:
                            counts['same_city_pairs'] += 1
                            continue
                        road = edges.get((src,c))
                        if not road:
                            continue
                        counts['adjacent_pairs'] += 1
                        factor = COSTS['rank_multipliers'][rank[c]]
                        back = COSTS['rank_multipliers'][rank[src]]
                        travel = 2 * road['days'] * (factor+back) + 2 * road['toll']
                        tax = .03 * (1 + .02 * (rank[c]-5))
                        lot = min(stock, quantity, 40//size[p])
                        net = lot * (price*(1-tax)-ask-.05*size[p]*factor) - travel
                        counts['positive_pairs'] += net > 1e-8
            for addr in selected:
                city,pid = addr.split('/')
                flow = row["flows"][city].get(pid,{})
                if mode == 'isolated':
                    flow = dict(zip(header["columns"]["flows"],flow))
                v = flow.get("processing_output",0)+flow.get("base_output",0)
                chain[addr]["production"] += v
                chain[addr]["active"] += v>0
                chain[addr]["sales"] += sum(n for c,n,_ in sales[pid] if c==city)
                chain[addr]["wanted"] += sum(n for c,n,_ in buys[pid] if c==city)
        assert next(records)["complete"] and next(records,None) is None
    return {"sha256":hash_file(path), "region":counts, "chain":chain}


edges = {}
for r in roads:
    edges[r['from'], r['to']] = edges[r['to'],r['from']] = r
for mode, path in zip(("isolated","A","B"), sys.argv[1:4], strict=True):
    result[mode] = compare(Path(path),mode)
Path(sys.argv[4]).write_text(json.dumps(result,indent=2)+"\n")
