"""Independent order, escrow, cargo and per-movement checks for schema 16."""
import argparse
from collections import Counter, defaultdict
from decimal import Decimal
import json
from pathlib import Path
from time import perf_counter

from gom_c01b3ar1_orders_check import write
from gom_c01b3ar2_purchase_check import analyze, compare, read_run, rows
from gom_c01be52c1_private_check import equal


def check_movements(run, out):
    trace = Path(run["trace"])
    movements = defaultdict(dict)
    jobs = defaultdict(dict)
    by_movement = defaultdict(list)
    order_rows = {}
    for row in rows(trace, "orders_daily"):
        if row["event"] != "CANCELLED":
            key = (row["day"], row["id"])
            assert key not in order_rows
            order_rows[key] = row
    balances = {k: int(v["desired"]) for k, v in order_rows.items()}
    for row in rows(trace, "mixed_movements"):
        phase = row["phase"]
        if phase.endswith("_failed"):
            continue
        phases = movements[row["movement_id"]]
        assert phase not in phases
        phases[phase] = row
    for row in rows(trace, "mixed_jobs"):
        phase = row["phase"]
        key = row["job_id"]
        assert row["escrow"] == "job:" + key
        assert phase not in jobs[key]
        jobs[key][phase] = row
        by_movement[row["movement_id"], phase].append(row)
        assert row["goods_city"] == row["destination"]
        assert row["reward_city"] == (row["source"] if row["origin"] == "sale" else row["destination"])
        if row["origin"] == "sale":
            assert Decimal(row["goods"]) > Decimal(row["reward"])
        if phase == "accepted":
            qty = int(row["qty"])
            assert 0 < qty <= int(row["planned_qty"])
            for side, city in (("buy", row["destination"]), ("sell", row["source"])):
                oid = row[side+"_id"]
                primary = row["origin"] == ("purchase" if side == "buy" else "sale")
                if not oid:
                    assert not primary and int(row[side+"_before"]) == 0
                    continue
                link = (row["day"], oid)
                before = int(row[side+"_before"])
                assert before == balances[link] and before > 0
                morning = order_rows[link]
                assert (morning["city"], morning["side"], morning["product"]) == (city, side, row["pid"])
                if primary:
                    assert qty <= before and morning["created"] == row["created"]
                balances[link] -= min(qty, before)
    actual_legs = defaultdict(list)
    travel = defaultdict(list)
    for row in rows(trace, "finance_transactions"):
        if row["related_id"].startswith("job:"):
            actual_legs[row["related_id"],row["reason"]].append(row)
        if row["reason"].startswith("carrier_travel"):
            travel[row["related_id"]].append(row)
    expected_market = Counter()
    for ident, phases in movements.items():
        begin = phases["depart"] if "depart" in phases else phases["opening"]
        end = phases["arrive"] if "arrive" in phases else phases["pending"]
        assert len(phases) == 2
        start_jobs = by_movement[ident, "accepted" if "depart" in phases else "opening"]
        end_jobs = by_movement[ident, "delivered" if "arrive" in phases else "pending"]
        assert {r["job_id"] for r in start_jobs} == {r["job_id"] for r in end_jobs}
        assert len({r["pid"] for r in start_jobs}) == len(start_jobs) == int(begin["jobs"])
        assert sum(int(r["capacity_used"]) for r in start_jobs) == int(begin["capacity_used"]) <= int(begin["npc_capacity"])
        for key in ("npc", "source", "destination", "jobs", "capacity_used", "departure", "arrival", "travel_paid"):
            assert begin[key] == end[key]
        if "depart" in phases:
            assert begin["day"] == begin["departure"]
            train = travel[ident]
            equal(sum((Decimal(x["amount"]) for x in train), Decimal(0)), Decimal(begin["travel_paid"]))
            assert all(x["from_id"] == begin["npc"] and x["day"] == begin["day"] for x in train)
        if "arrive" in phases:
            assert int(end["day"]) >= int(end["arrival"])
        for event, operation in (("accepted", "reserve"), ("delivered", "pay")):
            transactions = set()
            for row in by_movement[ident,event]:
                assert all(row[key] == begin[key] for key in ("npc","source","destination","arrival"))
                assert row["accepted"] == begin["departure"]
                city = row["source"] if event == "accepted" else row["destination"]
                field = "npc_out" if event == "accepted" else "npc_in"
                qty = int(row["qty"])
                expected_market[row["day"],city,row["pid"],field] += qty
                if event == "delivered":
                    assert 0 <= Decimal(row["market_net"]) <= Decimal(qty) + Decimal("0.000001")
                for pocket in ("goods","reward"):
                    legs = actual_legs.pop((row["escrow"],f"commission_{pocket}_{operation}"), [])
                    amount = Decimal(row[pocket])
                    if amount == 0:
                        assert not legs
                        continue
                    assert len(legs) == 1
                    leg = legs[0]
                    transactions.add(leg["transaction_id"])
                    escrow_side, other = ("to", "from") if operation == "reserve" else ("from", "to")
                    assert (leg[escrow_side+"_type"],leg[escrow_side+"_id"],leg[escrow_side+"_subaccount"]) == ("escrow",row["escrow"],pocket)
                    account = ("city_private",row[pocket+"_city"])
                    if operation == "pay":
                        account = ("city_private",row["source"]) if pocket == "goods" else ("npc",row["npc"])
                    assert (leg[other+"_type"],leg[other+"_id"]) == account
                    assert leg["day"] == row["day"] and leg["pid"] == row["pid"] and int(float(leg["qty"])) == qty
                    equal(Decimal(leg["amount"]), amount)
            if event == "accepted":
                transactions.update(r["transaction_id"] for r in travel[ident])
            assert len(transactions) <= 1
    assert not actual_legs, "orphan mixed escrow"
    for _, phases in jobs.items():
        first = phases["accepted"] if "accepted" in phases else phases["opening"]
        last = phases["delivered"] if "delivered" in phases else phases["pending"]
        assert len(phases) == 2
        for key in ("movement_id","npc","source","destination","pid","qty","capacity_used","origin",
                    "goods","reward","goods_city","reward_city","buy_id","sell_id","created","accepted"):
            assert first[key] == last[key]
    for row in rows(trace,"city_product_flows_daily"):
        for field in ("npc_in","npc_out"):
            qty = expected_market.pop((row["day"],row["city_id"],row["pid"],field),0)
            assert Decimal(row[field])+Decimal("0.000001") >= qty
    assert not expected_market
    summarize_mixed(run,out,movements,by_movement)


def summarize_mixed(run, out, movements, by_movement):
    trace = Path(run["trace"])
    comparisons = []
    for days in sorted({120,run["days"]} if run["days"] >= 120 else {run["days"]}):
        end = 120 + days
        totals = Counter()
        cities = defaultdict(Counter)
        origins = defaultdict(Counter)
        routes = defaultdict(Counter)
        distribution = Counter()
        waits = {}
        for ident, phases in movements.items():
            for phase in ("depart","arrive","opening","pending"):
                m = phases.get(phase)
                if not m or int(m["day"]) > end:
                    continue
                if phase in ("opening", "pending"):
                    totals.update({phase+"_moves":1,phase+"_jobs":int(m["jobs"])})
                route = routes[m["source"],m["destination"]]
                if phase == "depart":
                    totals.update(loaded_moves=1, used=int(m["capacity_used"]), capacity=int(m["npc_capacity"]),
                                  loaded_travel=float(m["travel_paid"]))
                    route.update(moves=1, jobs=int(m["jobs"]), cap_used=int(m["capacity_used"]))
                    distribution[int(m["jobs"])] += 1
                section = {"depart":"accepted","arrive":"delivered","opening":"opening","pending":"pending"}[phase]
                for j in by_movement[ident,section]:
                    group = origins[j["origin"]]
                    group.update({section:1,section+"_qty":int(j["qty"])})
                    if phase == "depart":
                        totals.update(accepted=1, quantity=int(j["qty"]), basic_reward=float(j["basic_reward"]),
                                      reward_reserved=float(j["reward"]))
                        cities[j["goods_city"]]["goods_reserved"] += float(j["goods"])
                        cities[j["reward_city"]][j["origin"]+"_reward_reserved"] += float(j["reward"])
                        origin = j["buy_id"] if j["origin"] == "purchase" else j["sell_id"]
                        wait = int(j["day"])-int(j["created"])
                        if origin not in waits:
                            waits[origin] = wait
                            group.update(first_wait_days=wait,first_orders=1)
                        group["all_wait_days"] += wait
                    elif phase == "arrive":
                        totals.update(delivered=1, delivered_qty=int(j["qty"]), delivered_capacity=int(j["capacity_used"]),
                                      reward_paid=float(j["reward"]), market_net=float(j["market_net"]))
                        cities[j["source"]]["goods_received"] += float(j["goods"])
                        cities[j["reward_city"]][j["origin"]+"_reward_paid"] += float(j["reward"])
                        if j["origin"] == "sale":
                            cities[j["source"]]["sale_net"] += float(j["goods"])-float(j["reward"])
                        group["travel_days"] += int(j["day"])-int(j["accepted"])
        for r in rows(trace,"finance_npc_recirculation_daily"):
            if r["kind"] == "empty" and r["status"] == "settled" and int(r["day"]) <= end:
                totals["empty_travel"] += float(r["paid"])
        roster = {x["npc_id"]:int(x["capacity"]) for x in rows(trace,"npc_daily") if int(x["day"]) == end}
        for r in rows(trace,"npc_empty_moves"):
            if r["phase"] == "depart" and int(r["day"]) <= end:
                totals["empty_moves"] += 1
                totals["empty_capacity"] += roster[r["npc_id"]]
        for r in rows(trace,"mixed_plans"):
            if int(r["day"]) <= end:
                totals.update(candidate_routes=1,initial_candidate_jobs=int(r["initial"]),
                              retained_candidate_jobs=int(r["retained"]),
                              capacity_limited=int(r["capacity_limited"]),budget_limited=int(r["budget_limited"]))
        for r in rows(trace,"mixed_rechecks"):
            if int(r["day"]) <= end:
                totals["recheck_dropped"] += int(r["planned_jobs"])-int(r["retained_jobs"])
        balances = {r["city_id"]:r["closing_position"] for r in rows(trace,"finance_private_daily") if int(r["day"]) == end}
        for r in rows(trace,"orders_daily"):
            if int(r["day"]) == end and r["event"] != "CANCELLED" and r["side"] == "sell":
                cities[r["city"]]["morning_sell_qty"] += int(r["desired"])
        write(out/f"city_costs_{days}.csv", [dict(city=k,private_end=v,**cities[k]) for k,v in sorted(balances.items())])
        write(out/f"origins_{days}.csv", [dict(origin=k,**v) for k,v in sorted(origins.items())])
        write(out/f"routes_{days}.csv", [dict(source=a,destination=b,**v) for (a,b),v in sorted(routes.items())])
        write(out/f"distribution_{days}.csv", [dict(jobs=k,movements=v) for k,v in sorted(distribution.items())])
        totals["all_moves"] = totals["loaded_moves"] + totals["empty_moves"]
        totals["travel_paid"] = totals["loaded_travel"] + totals["empty_travel"]
        totals["net"] = totals["reward_paid"] - totals["travel_paid"]
        comparisons.append(dict(days=days,single_moves=distribution[1],**totals))
    write(out/"mixed_totals.csv",comparisons)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("days",type=int)
    p.add_argument("run",type=Path)
    p.add_argument("--equal",type=Path)
    p.add_argument("--analysis",type=Path)
    p.add_argument("--master",type=Path,default=Path("data"))
    args = p.parse_args()
    run = read_run(args.run,args.days)
    if args.equal:
        compare(run,read_run(args.equal,args.days),True)
    if args.analysis:
        started = perf_counter()
        args.analysis.mkdir(parents=True,exist_ok=True)
        analyze(run,args.master,args.analysis)
        if run["order_mode"] == "mixed_v1":
            check_movements(run,args.analysis)
        (args.analysis/"elapsed.txt").write_text(f"{perf_counter()-started:.3f}\n")
    print("OK")
