"""Independently reconcile the design balance with the runtime nominal snapshot."""
import argparse
import csv
import heapq
import json
from collections import Counter, defaultdict
from pathlib import Path

from gom_c02c_mr1_purpose_stock_check import close, hash_file

ROOT = Path(__file__).resolve().parents[2]
DATA = ROOT / "data"
DESIGN = ROOT / "others/specs/gom_phase4c02c_adjustment_city_product_2026-12-07.txt"
SAMPLES = (
    ("PR006", "RE0003", "RE0005"),
    ("PR003", "RE0004", "RE0003"),
    ("PR002", "RE0004", "RE0007"),
    ("PR027", "RE0007", "RE0003"),
    ("PR083", "RE0010", "RE0003"),
    ("PR017", "RE0003", "RE0005"),
    ("PR016", "RE0002", "RE0003"),
)


def table(path):
    with path.open(encoding="utf-8-sig", newline="") as source:
        return list(csv.DictReader(source))


def routes(roads, ranks, costs, used=22.5, tax_factor=1.0, travel_factor=1.0, service=0.5):
    graph = defaultdict(list)
    for row in roads:
        for a, b in ((row["from"], row["to"]), (row["to"], row["from"])):
            days = row["days"]
            mult = costs["rank_multipliers"][min(max(ranks[b], 1), 10)]
            travel = costs["travel_per_day"] * days * mult * travel_factor
            tax = costs["tax_per_capacity"] * used * mult * tax_factor
            toll = row["toll"] if costs["pay_toll"] else 0.0
            graph[a].append((b, row["route_id"], days, travel, tax, toll))

    found = {}
    for start in sorted(ranks):
        queue = [(0.0, 0, (), start, (start,), 0.0, 0.0, 0.0, 0.0)]
        visited = set()
        while queue:
            _, days, ids, city, cities, travel, tax, toll, old_fee = heapq.heappop(queue)
            if city in visited:
                continue
            visited.add(city)
            found[start, city] = (days, cities, travel, tax, toll, old_fee)
            for nxt, route, duration, tr, tx, tl in graph[city]:
                if nxt not in visited:
                    cost = travel + tr + tax + tx + toll + tl + service * (days + duration)
                    heapq.heappush(queue, (round(cost, 10), days + duration, ids + (route,), nxt, cities + (nxt,),
                        travel + tr, tax + tx, toll + tl, old_fee + 3 + 0.25 * used * duration))
    return found


def wholesale(base, size, rank, costs, route, used=22.5, policy="B"):
    days, _, travel, tax, toll, old_fee = route
    per_unit = size / max(size, used)
    freight = (travel + tax + toll) * per_unit
    charge = 0.5 * days * per_unit + 0.02 * base
    sale_tax = min(max(costs["sale_tax"] * (1 + costs["rank_tax_k"] * (rank - 5)), 0), 0.5)
    landed = {"A": base + freight, "B": base + freight + charge, "C": base + old_fee * per_unit}[policy]
    return freight, landed / (1 - sale_tax)


def allocate(net, products, paths, ranks, costs):
    references, incoming, unmet = {}, {}, {}
    longer_fresh = []
    for pid, product in products.items():
        base = float(product["base_price"])
        size = int(product["carry_size"])
        supply = {city: max(net[city, pid], 0.0) for city in ranks}
        demand = {city: max(-net[city, pid], 0.0) for city in ranks}
        remaining = demand.copy()
        candidates = []
        for origin, amount in supply.items():
            if amount <= 1e-10 or size > 30:
                continue
            for dest, shortage in demand.items():
                if shortage > 1e-10 and (origin, dest) in paths:
                    path = paths[origin, dest]
                    _, price = wholesale(base, size, ranks[dest], costs, path)
                    candidates.append((price, path[0], origin, dest))
        assigned = defaultdict(list)
        for price, days, origin, dest in sorted(candidates, key=lambda row: (round(row[0], 10), *row[1:])):
            qty = min(supply[origin], remaining[dest])
            if qty <= 1e-10:
                continue
            supply[origin] -= qty
            remaining[dest] -= qty
            assigned[dest].append([origin, qty, price, days])
            if product["decay_review"] == "H" and days > 2:
                longer_fresh.append([pid, origin, dest, days, qty])
        for city in ranks:
            key = city, pid
            incoming[key] = assigned[city]
            unmet[key] = remaining[city]
            amount = demand[city] - remaining[city]
            references[key] = (sum(q * p for _, q, p, _ in assigned[city]) / amount if amount > 1e-10
                else base if demand[city] <= 1e-10 else None)
            close(sum(q for _, q, _, _ in assigned[city]) + remaining[city], demand[city], key)
    return references, incoming, unmet, longer_fresh


def analyze(trace):
    snapshot = json.loads(trace.read_text(encoding="utf-8"))
    city_rows = table(DATA / "cities.csv")
    ranks = {row["city_id"]: int(row["CityRANK"]) for row in city_rows}
    roads = [{**row, "days": int(row["days"]), "toll": float(row["toll"])} for row in table(DATA / "routes.csv")]
    costs = snapshot["costs"]
    assert ranks == snapshot["legacy_ranks"] and roads == snapshot["routes"]
    effective = {row["city_id"]: int(row["rank_candidate"]) for row in table(DATA / "economy_v1/cities.csv")}
    assert effective == snapshot["ranks"]
    assert costs == {"travel_per_day": 2, "tax_per_capacity": 0.05, "pay_toll": True, "sale_tax": 0.03,
        "rank_tax_k": 0.02, "rank_multipliers": [0, .85, .9, .95, 1, 1.05, 1.1, 1.15, 1.2, 1.25, 1.3]}
    products = {row["product_id"]: row for row in table(DATA / "economy_v1/products.csv")
        if row["product_id"] in snapshot["products"]}
    assert len(ranks) == 24 and len(products) == 82
    assert products.keys() == snapshot["products"].keys()
    for pid, row in products.items():
        assert float(row["base_price"]) == snapshot["products"][pid]["base"], pid
        assert int(row["carry_size"]) == snapshot["products"][pid]["size"], pid
    with DESIGN.open(encoding="utf-8-sig", newline="") as source:
        for _ in range(3):
            next(source)
        design = {(row["city_id"], row["product_id"]): row for row in csv.DictReader(source)
            if row["city_id"] in ranks and row["product_id"] in products}
    runtime = {(city, pid): snapshot["nominal"][city][pid] for city in ranks for pid in products}
    assert runtime.keys() == design.keys()
    fields = ("s", "h", "i", "b", "p")
    modeled = {key: dict(zip(fields, (float(row["base"]) + float(row["processing_output"]),
        float(row["household"]), float(row["processing_input"]), float(row["business"]), float(row["public"]))))
        for key, row in design.items()}
    differences = {field: sorted(((abs(row[field] - modeled[key][field]), *key, row[field], modeled[key][field])
        for key, row in runtime.items()), reverse=True) for field in fields}
    net = {key: row["s"] - sum(row[field] for field in fields[1:]) for key, row in runtime.items()}
    theoretical = {key: float(row["net_before_transport"]) for key, row in design.items()}
    paths = routes(roads, ranks, costs)
    refs, allocations, unmet, fresh = allocate(net, products, paths, ranks, costs)
    design_refs, _, _, _ = allocate(theoretical, products, paths, ranks, costs)
    effective_refs, _, _, _ = allocate(net, products, routes(roads, effective, costs), effective, costs)
    variants = {
        "50%": (15, routes(roads, ranks, costs, 15)),
        "75%": (22.5, paths),
        "100%": (30, routes(roads, ranks, costs, 30)),
        "100% tax .9": (30, routes(roads, ranks, costs, 30, tax_factor=.9)),
        "100% travel .7": (30, routes(roads, ranks, costs, 30, travel_factor=.7)),
    }
    samples = []
    for pid, origin, dest in SAMPLES:
        base = float(products[pid]["base_price"])
        size = int(products[pid]["carry_size"])
        path = paths[origin, dest]
        key = dest, pid
        samples.append(dict(product=pid, origin=origin, destination=dest, path=path[1], days=path[0], base=base,
            variants={name: wholesale(base, size, ranks[dest], costs, graph[origin, dest], used)
                for name, (used, graph) in variants.items()},
            abc_75={policy: wholesale(base, size, ranks[dest], costs, path, policy=policy)[1] for policy in "ABC"},
            old_fee_100=variants["100%"][1][origin, dest][5] * size / 30,
            nominal=net[key], runtime_r=refs[key] if any(runtime[key][k] for k in fields) else None,
            modeled_r=design_refs[key], candidate_rank_r=effective_refs[key], allocations=allocations[key], unmet=unmet[key]))
    inputs = defaultdict(list)
    for row in table(DATA / "economy_v1/recipe_inputs.csv"):
        inputs[row["type_id"], row["recipe_no"]].append((row["product_id"], float(row["qty_per_output"])))
    margins = []
    recipes = {(row["type_id"], row["recipe_no"]): row["output_pid"]
        for row in table(DATA / "economy_v1/recipes.csv")}
    for placement in table(DATA / "economy_v1/recipe_shares.csv"):
        city, kind, number = (placement[key] for key in ("city_id", "type_id", "recipe_no"))
        if float(placement["share_pct"]) <= 0:
            continue
        pid = recipes[kind, number]
        required = inputs[kind, number]
        if pid not in products or any(p not in products for p, _ in required):
            continue

        def reference(p):
            return refs[city, p] or float(products[p]["base_price"])

        cost = sum(qty * reference(p) for p, qty in required)
        output = reference(pid)
        margins.append((cost / output, city, kind, number, cost, output))
    status = Counter()
    ratios = []
    for key, ref in refs.items():
        if not any(runtime[key][k] for k in fields):
            status["inactive"] += 1
        elif net[key] >= -1e-10:
            status["local"] += 1
        else:
            status["missing" if ref is None else "partial" if unmet[key] > 1e-10 else "full"] += 1
            if ref is not None:
                ratios.append((ref / float(products[key[1]]["base_price"]), *key, ref))
    city_provinces = {row["city_id"]: row["province"] for row in city_rows}
    partial = [(city, pid, -net[city, pid], gap) for (city, pid), gap in unmet.items()
        if gap > 1e-10 and allocations[city, pid]]
    out_of_pilton = [q for (city, _), rows in allocations.items() if city_provinces[city] == "Pilton"
        for origin, q, _, _ in rows if city_provinces[origin] != "Pilton"]
    extra = {"wolkes_flour": refs["RE0007", "PR083"], "design_wolkes_flour": design_refs["RE0007", "PR083"]}
    return {key: snapshot[key] for key in ("source", "engine", "day", "master", "settings", "next_rng")} | {
        "trace_sha256": hash_file(trace), "trace_bytes": trace.stat().st_size, "cities": len(ranks),
        "products": len(products), "roads": len(roads),
        "rank_deltas": {city: [ranks[city], effective[city]] for city in ranks if ranks[city] != effective[city]},
        "candidate_rank_max_price_delta": max((abs(ref - effective_refs[key]), *key, ref, effective_refs[key])
            for key, ref in refs.items() if ref is not None and effective_refs[key] is not None),
        "nominal_deltas": {field: {"beyond_rounding": sum(row[0] > 1e-6 + 1e-12 for row in rows), "maximum": rows[0]}
            for field, rows in differences.items()},
        "net_delta_max": max((abs(net[key] - theoretical[key]), *key, net[key], theoretical[key]) for key in net),
        "samples": samples, "additional_references": extra,
        "partial": partial, "pilton_outside_allocations": len(out_of_pilton), "regional": status, "regional_high": sorted(ratios, reverse=True)[:7],
        "fresh_long_count": len(fresh), "fresh_long_examples": sorted(fresh, key=lambda row: -row[3])[:5],
        "margin_counts": {"recipes": len(margins), "negative": sum(row[0] > 1 for row in margins)},
        "margin_high": sorted(margins, reverse=True)[:7],
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path)
    args = parser.parse_args()
    print(json.dumps(analyze(args.trace), ensure_ascii=False, indent=2))
