"""Summarize pre-NPC order observations independently of end-of-day postings."""
import argparse
import csv
import json
from collections import Counter, defaultdict
from pathlib import Path
from time import perf_counter

from gom_c01b3a_industry_demand_check import verify_markets_and_logistics
from gom_c01be52c3a_finite_check import verify_opening_funds
from gom_c01be53_external_diagnose import diagnose, file_rows


def write(path, rows):
    fields = list(dict.fromkeys(key for row in rows for key in row))
    with path.open("w", newline="", encoding="utf-8") as out:
        writer = csv.DictWriter(out, fields, restval=0)
        writer.writeheader()
        writer.writerows(rows)


def summarize(folder, master, start, days):
    cities = {r["city_id"]: Counter() for r in file_rows(master / "cities.csv")}
    products = defaultdict(Counter)
    lifetimes = Counter()
    unique = set()
    live = {}
    daily = defaultdict(Counter)
    pairs = defaultdict(set)
    neighbors = defaultdict(set)
    for route in file_rows(master / "routes.csv"):
        src, dst = route["from"], route["to"]
        neighbors[src].add(dst)
        neighbors[dst].add(src)
    for r in file_rows(folder / "orders_daily.csv"):
        day = int(r["day"])
        if day > start + days:
            break
        identity = int(r["id"])
        city = cities[r["city"]]
        event = r["event"]
        city[event] += 1
        unique.add(identity)
        if event == "CANCELLED":
            lifetimes[r["side"], "cancelled", int(r["created"]) <= start, day - int(r["created"])] += 1
            live.pop(identity, None)
            continue
        live[identity] = (r["side"], int(r["created"]))
        side = r["side"]
        city[side] += 1
        if event == "issued":
            city["issued_" + side] += 1
        if int(r["registered"]):
            pairs[day, r["product"], side].add(r["city"])
        qty = int(r["desired"])
        city["unregistered"] += int(r["registered"] == "0")
        no_partner = int(r["partners"] == "0" and r["registered"] == "1")
        city["no_partner"] += no_partner
        city["no_supplier" if side == "buy" else "no_buyer"] += no_partner
        for field in ("route_blocks", "capacity_blocks", "funds_blocks", "margin_blocks", "conflict"):
            city[field] += int(r[field])
        for reason in r["reasons"].split("+"):
            city[reason + "_days"] += 1
        prod = products[r["product"]]
        prod[side + "_qty_days"] += qty
        prod[side + "_open_days"] += 1
        prod[side + "_max"] = max(qty, prod[side + "_max"])
        sample = daily[r["city"], day]
        sample["open"] += 1
        for label in ("adjacent", "remote"):
            feasible = int(int(r[label + "_qty"]) > 0)
            sample[label] += feasible
            city[label + "_" + side] += feasible
    for side, created in live.values():
        lifetimes[side, "right_censored", created <= start, start + days - created + 1] += 1
    for (day, pid, side), locations in pairs.items():
        opposite = pairs.get((day, pid, "buy" if side == "sell" else "sell"), set())
        for cid in locations:
            cities[cid]["no_adjacent_partner_" + side] += neighbors[cid].isdisjoint(opposite)
    zero_periods = []
    for cid, city in cities.items():
        run = 0
        for day in range(start + 1, start + days + 1):
            sample = daily[cid, day]
            empty = sample["open"] == 0
            if run and not empty:
                zero_periods.append(dict(days=days, city=cid, first=day-run, last=day-1, length=run))
            run = run + 1 if empty else 0
            city["zero_days"] += empty
            city["longest_zero_run"] = max(city["longest_zero_run"], run)
            city["no_adjacent_days"] += sample["adjacent"] == 0
            city["no_candidate_days"] += sample["adjacent"] + sample["remote"] == 0
        if run:
            zero_periods.append(dict(days=days, city=cid, first=start+days-run+1, last=start+days, length=run))
        city["mean_open"] = round((city["buy"] + city["sell"]) / days, 3)
    return {
        "zero_periods": zero_periods,
        "city": [dict(days=days, city=cid, **values) for cid, values in cities.items()],
        "product": [dict(days=days, product=pid, **values) for pid, values in sorted(products.items())],
        "lifetime": [dict(days=days, side=side, status=status, predates_window=int(earlier), duration=age, count=count)
                     for (side, status, earlier, age), count in sorted(lifetimes.items())],
        "comparison": [dict(days=days, unique=len(unique), open_end=len(live),
                            **sum((Counter({k: v for k, v in c.items() if k in
                            ("issued", "updated", "shrunk", "CANCELLED", "buy", "sell")})
                                for c in cities.values()), Counter()))],
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    for arg in ["folder", "master", "out"]:
        parser.add_argument(arg, type=Path)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    meta = json.loads((args.folder / "session.txt").read_text())
    assert meta["schema_version"] == 13 and meta["order_mode"] == "observe_v1"
    started = perf_counter()
    results = defaultdict(list)
    for length in sorted({120, meta["days"]}):
        for name, rows in summarize(args.folder, args.master, meta["start_day"], length).items():
            results[name].extend(rows)
    for name, rows in results.items():
        write(args.out / (name + ".csv"), rows)
    _, checks = diagnose(args.folder, args.master, ("RE0004", "RE0003", "PR002"))
    verify_opening_funds(args.folder)
    checks.update(verify_markets_and_logistics(args.folder, meta))
    checks["analysis_seconds"] = round(perf_counter() - started, 2)
    (args.out / "reconciliation.txt").write_text(json.dumps(checks, indent=2, default=str))
