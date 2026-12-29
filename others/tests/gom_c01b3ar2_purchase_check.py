"""Validate complete R-2 runs; reconcile orders, transport and finance independently."""
import argparse
import json
import re
from collections import Counter, defaultdict
from decimal import Decimal
from pathlib import Path
from time import perf_counter

from gom_c01be53_external_diagnose import diagnose, file_rows
from gom_c01be52c1_private_check import equal
from gom_c01be52c3a_finite_check import verify_opening_funds
from gom_c01b3a_industry_demand_check import verify_markets_and_logistics, carrier_activity, price_gaps
from gom_c01b3ar1_orders_check import summarize, write


def read_run(path, days, seed=40401):
    run = json.loads(path.read_text())
    assert run["complete"] is True and run["seed"] == seed and run["start_day"] == 120
    assert run["days"] == days and run["end_day"] == 120 + days
    assert isinstance(run["rng"], int) and 0 <= run["rng"] <= 0xFFFFFFFF
    assert [row["day"] for row in run["rows"]] == list(range(120, 121 + days))
    assert all(re.fullmatch("[0-9a-f]{64}", row[field]) for row in run["rows"] for field in ("state", "orders"))
    if run["tracking"] != "off":
        folder = Path(run["trace"])
        assert not (folder / "incomplete.txt").exists()
        meta = json.loads((folder / "session.txt").read_text())
        assert meta["end_reason"] == "stopped" and meta["start_day"] == 120 and meta["last_day"] == 120 + days
        assert meta["days"] == days
    else:
        assert run["trace"] == ""
    return run


def compare(left, right, orders):
    assert left["rng"] == right["rng"]
    for a, b in zip(left["rows"], right["rows"], strict=True):
        assert a["day"] == b["day"] and a["state"] == b["state"], (a, b)
        if orders:
            assert a["orders"] == b["orders"], (a, b)


def rows(folder, table):
    return file_rows(folder / (table + ".csv"))


def reconcile_jobs(folder, stop, table="purchase_jobs", final=False):
    jobs = defaultdict(dict)
    orders = { (int(r["day"]), int(r["id"])): int(r["desired"])
               for r in rows(folder, "orders_daily") if r["event"] != "CANCELLED" }
    detailed_orders = table == "dual_jobs"
    city_costs = defaultdict(Counter)
    by_origin = defaultdict(Counter)
    orders_morning = {(int(r["day"]), int(r["id"])): r for r in rows(folder, "orders_daily")
                      if r["event"] != "CANCELLED"} if detailed_orders else {}
    previous = dict(orders)
    deliveries = {(r["delivery_id"], r["phase"]): r for r in rows(folder, "npc_deliveries")}
    legs = defaultdict(list)
    for r in rows(folder, "finance_transactions"):
        if r["reason"].startswith(("commission_goods_", "commission_reward_")):
            legs[r["related_id"], r["reason"]].append(r)
    totals = Counter()
    first_by_order = {}
    groups = {label: defaultdict(Counter) for label in ("source", "destination", "pid", "npc")}
    freight = Counter()
    for r in rows(folder, table):
        job = int(r["job_id"])
        event = r["event"]
        day = int(r["day"])
        if day > stop:
            continue
        if event in ("reserve_failed", "delivery_failed"):
            totals[event] += 1
            continue
        assert event not in jobs[job]
        jobs[job][event] = r
        totals[event] += 1
        qty = int(r["quantity"])
        for key, group in groups.items():
            group[r[key]].update({event: 1, event + "_qty": qty})
        totals[event + "_qty"] += qty
        origin = r.get("origin", "purchase")
        assert origin in ("purchase", "sale")
        assert r["goods_city"] == r["destination"]
        assert r["reward_city"] == (r["source"] if origin == "sale" else r["destination"])
        by_origin[origin].update({event: 1, event+"_qty": qty})
        if origin == "sale":
            assert Decimal(r["goods"]) > Decimal(r["reward"])
        equal(Decimal(r["goods"]), qty * Decimal(r["goods_unit_price"]))
        if event == "accepted":
            primary = "sell" if origin == "sale" else "buy"
            for side, city, prefix in (("buy", r["destination"], ""), ("sell", r["source"], "sell_")):
                order_id = r[side + "_id"]
                if not order_id:
                    assert side != primary
                    if side == "sell":
                        assert int(r["sell_assigned"]) == 0
                    if detailed_orders:
                        assert int(r[prefix+"open_before"]) == int(r[prefix+"open_after"]) == 0
                    by_origin[origin]["without_opposite_order"] += 1
                    continue
                key = (day, int(order_id))
                adjustment = min(qty, previous[key])
                if side == "sell":
                    assert int(r["sell_assigned"]) == adjustment
                if side == "buy" or detailed_orders:
                    assert int(r[prefix+"open_before"]) == previous[key]
                    assert int(r[prefix+"open_after"]) == previous[key] - adjustment
                previous[key] -= adjustment
                if detailed_orders:
                    observed = orders_morning[key]
                    assert (observed["side"], observed["city"], observed["product"]) == (side, city, r["pid"])
                    if side == primary:
                        assert r["created"] == observed["created"]
                if side == primary:
                    assert adjustment == qty
                    label = "full_allocation" if previous[key] == 0 else "partial_accept"
                    totals[label] += 1
                    by_origin[origin][label] += 1
                    wait = day - int(r["created"])
                    if order_id not in first_by_order:
                        first_by_order[order_id] = wait
                        by_origin[origin].update(first_wait_days=wait, accepted_origin_orders=1)
                    by_origin[origin]["all_accept_wait_days"] += wait
            totals["sell_assigned"] += int(r["sell_assigned"])
            city_costs[r["reward_city"]].update({origin+"_reward_reserved": float(r["reward"]),
                                                   origin+"_jobs_as_payer": 1})
            city_costs[r["goods_city"]]["goods_reserved"] += float(r["goods"])
        if event == "delivered":
            by_origin[origin]["travel_days"] += day - int(r["accepted"])
            city_costs[r["source"]]["goods_received"] += float(r["goods"])
            city_costs[r["goods_city"]]["delivered_goods_paid"] += float(r["goods"])
            city_costs[r["reward_city"]][origin+"_reward_paid"] += float(r["reward"])
            if origin == "sale":
                city_costs[r["source"]]["sale_net_inflow"] += float(Decimal(r["goods"]) - Decimal(r["reward"]))
            totals["market_net"] += float(r["net_market"])
            totals["delivery_wait_days"] += day - int(r["created"])
            totals["need_disappeared"] += float(r["need_without_job"]) < 1.0
        if event in ("accepted", "delivered"):
            city = r["source"] if event == "accepted" else r["destination"]
            field = "npc_out" if event == "accepted" else "npc_in"
            freight[day, city, r["pid"], field] += qty
            phase = "depart" if event == "accepted" else "arrive"
            d = deliveries[f"{r['npc']}-{r['accepted']}", phase]
            assert d["src"] == r["source"] and d["dst"] == r["destination"] and d["pid"] == r["pid"]
            assert d["day"] == r["day"] and int(d["actual_qty"]) == qty
            if event == "delivered":
                equal(Decimal(d["net_stock_delta"]), Decimal(r["net_market"]))
                assert int(d["delivered_qty"]) == qty
            transaction_ids = set()
            for pocket in ("goods", "reward"):
                operation = "reserve" if event == "accepted" else "pay"
                matches = legs[r["escrow"], f"commission_{pocket}_{operation}"]
                if Decimal(r[pocket]) == 0 and not matches:
                    continue
                assert len(matches) == 1
                leg = matches[0]
                transaction_ids.add(leg["transaction_id"])
                assert int(float(leg["qty"])) == qty and leg["pid"] == r["pid"] and leg["day"] == r["day"]
                equal(Decimal(leg["amount"]), Decimal(r[pocket]))
                escrow_side, other = ("to", "from") if operation == "reserve" else ("from", "to")
                assert (leg[escrow_side+"_type"], leg[escrow_side+"_id"], leg[escrow_side+"_subaccount"]) == ("escrow", r["escrow"], pocket)
                actual_other = (leg[other+"_type"], leg[other+"_id"])
                expected_city = r["goods_city"] if pocket == "goods" else r["reward_city"]
                expected_other = ("city_private", expected_city if operation == "reserve" else r["source"])
                if operation == "pay" and pocket == "reward":
                    expected_other = ("npc", r["npc"])
                assert actual_other == expected_other
            assert len(transaction_ids) <= 1
    for r in rows(folder, "city_product_flows_daily"):
        day = int(r["day"])
        if day > stop:
            break
        for field in ("npc_out", "npc_in"):
            observed = freight.pop((day, r["city_id"], r["pid"], field), 0)
            assert Decimal(r[field]) + Decimal("0.000001") >= observed
    assert not freight
    for lifecycle in jobs.values():
        start = lifecycle.get("accepted") or lifecycle["opening"]
        end = lifecycle.get("delivered") or lifecycle.get("pending")
        assert not ("delivered" in lifecycle and "pending" in lifecycle)
        if final:
            assert end is not None
        if end:
            assert all(start[field] == end[field] for field in ("buy_id", "sell_id", "npc", "source", "destination", "pid", "quantity", "goods", "reward"))
        if "delivered" not in lifecycle:
            totals["in_transit_at_checkpoint"] += 1
            totals["in_transit_qty_at_checkpoint"] += int(start["quantity"])
    buy_ids = set()
    cancellation = Counter()
    for r in rows(folder, "orders_daily"):
        if r["side"] != "buy" or int(r["day"]) > stop:
            continue
        buy_ids.add(r["id"])
        if r["event"] == "CANCELLED":
            cancellation["natural_buy_cancel"] += 1
            cancellation["never_accepted_cancel"] += r["id"] not in first_by_order
    totals.update(cancellation)
    totals["unique_buy_orders"] = len(buy_ids)
    totals["unique_accepted_orders"] = len(first_by_order)
    totals["first_accept_wait_days"] = sum(first_by_order.values())
    for kind in ("unissued", "open_cap", "fully_allocated"):
        totals["gap_" + kind] = 0
    for r in rows(folder, "purchase_gaps"):
        if int(r["day"]) <= stop:
            totals["gap_" + r["kind"]] += 1
    if detailed_orders:
        assert sum(totals[name] for name in ("accepted", "opening", "delivered", "pending")) > 0
        groups.update(origin=by_origin, city_cost=city_costs)
    return dict(totals), groups


def analyze(run, master, out):
    started = perf_counter()
    folder = Path(run["trace"])
    meta = json.loads((folder / "session.txt").read_text())
    tables, checks = diagnose(folder, master, ("RE0004", "RE0003", "PR002"))
    if meta["finance_mode"] == "finite":
        verify_opening_funds(folder)
    if meta["detail"]:
        checks.update(verify_markets_and_logistics(folder, meta))
    comparisons = []
    attrs = {r["city_id"]: r["province"] for r in file_rows(master / "cities.csv")}
    for window in sorted({120, run["days"]} if run["days"] >= 120 else {run["days"]}):
        stop = 120 + window
        _, _, _, freight, _ = carrier_activity(folder, stop, 120)
        gathered = next(r for r in tables["comparison"] if r["days"] == window)
        gaps = price_gaps(folder, stop, attrs) if meta["detail"] else {}
        obs = summarize(folder, master, 120, window)
        private = [r for r in rows(folder, "finance_private_daily") if int(r["day"]) == stop]
        workshop_inputs = [r for r in rows(folder, "industry_inputs") if int(r["day"]) <= stop]
        required = sum(float(r["required_at_full"]) for r in workshop_inputs)
        gathered["workshop_input_fulfillment"] = sum(float(r["consumed"]) for r in workshop_inputs) / max(required, 1e-12)
        gathered["private_position_end"] = sum(float(r["closing_position"]) for r in private)
        gathered["private_at_zero_end"] = sum(float(r["closing_position"]) <= 1e-9 for r in private)
        # These files describe the morning observation. A purchase allocation can
        # remove an order that was present earlier that day.
        for record in obs["comparison"]:
            record.pop("open_end", None)
        for name in ("city", "product", "comparison"):
            write(out / f"orders_{name}_{window}.csv", obs[name])
        orders, groups = {}, {}
        if run["order_mode"] in ("purchase_v1", "dual_v1"):
            table = "dual_jobs" if (folder / "dual_jobs.csv").exists() else "purchase_jobs"
            orders, groups = reconcile_jobs(folder, stop, table, final=window == run["days"])
        for name, grouping in groups.items():
            write(out / f"jobs_{name}_{window}.csv", [dict(id=key, **v) for key, v in sorted(grouping.items())])
        comparisons.append({**gathered, **freight, **orders,
                            "interprovince_mid_gap": sum(v["gap_sum"] for v in gaps.values()) /
                                max(1, sum(v["gap_samples"] for v in gaps.values())) if meta["detail"] else ""})
    write(out / "comparison.csv", comparisons)
    write(out / "economy_city.csv", tables["city"])
    checks["analysis_seconds"] = round(perf_counter() - started, 3)
    (out / "reconciliation.txt").write_text(json.dumps(checks, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("expected_days", type=int)
    parser.add_argument("left", type=Path)
    parser.add_argument("--equal", type=Path)
    parser.add_argument("--orders", action="store_true")
    parser.add_argument("--analysis", type=Path)
    parser.add_argument("--master", type=Path, default=Path("data"))
    args = parser.parse_args()
    left = read_run(args.left, args.expected_days)
    if args.equal:
        compare(left, read_run(args.equal, args.expected_days), args.orders)
    if args.analysis:
        args.analysis.mkdir(parents=True, exist_ok=True)
        analyze(left, args.master, args.analysis)
    print("OK")
