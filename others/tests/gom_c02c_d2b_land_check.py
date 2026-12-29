"""Independently reconcile D-2b core quantities, forecast, custody and finite cash."""
import argparse
import json
import math
from collections import Counter, defaultdict, deque
from pathlib import Path
from time import perf_counter

import gom_c02c_d1_market_check as market
import gom_c02c_d2a_price_check as price

BASE = "153b1b9171b1853f119c7760a102ad4f4fc52e31"
TOL = 1e-6
flat, near, table_near = market.flat, market.near, market.table_near


def quantities(markets, actors, warehouse):
    counts = Counter()
    for (_, pid), q in markets.items():
        counts[pid] += q
    for npc in actors:
        counts.update(npc["cargo"])
    for entry in warehouse["entries"].values():
        if entry["kind"] == "relay":
            counts[entry["pid"]] += entry["qty"]
    return counts


def job_list(movement):
    return movement.get("jobs", [movement] if movement.get("movement_kind") == "commission" else [])


def balances(core, actors, warehouse):
    result = {"player/YOU/": core["player"]}
    result.update({f"city_public/{cid}/funds": cash for cid, cash in core["public"].items()})
    result.update({f"city_public/{cid}/treasury": core["treasury"].get(cid, 0) for cid in core["public"]})
    result.update({f"city_private/{cid}/": cash for cid, cash in core["private"].items()})
    for npc in actors:
        result[f"npc/{npc['id']}/"] = npc["cash"]
        for job in job_list(npc.get("carrier_job", {})):
            identifier = f"job:{job['job_id']}" if "movement_id" in job else f"{npc['id']}@{job['departure_day']}"
            for suffix in ("goods", "reward"):
                result[f"escrow/{identifier}/{suffix}"] = job[f"reserved_{suffix}"]
    for entry in warehouse["entries"].values():
        result[f"escrow/warehouse:{entry['id']}/storage"] = entry["held"]
        if entry["kind"] == "relay":
            job = entry["job"]
            for suffix in ("goods", "reward"):
                result[f"escrow/job:{job['job_id']}/{suffix}"] = job[f"reserved_{suffix}"]
    return result


def audit_custody(model, day, receipt):
    actors = receipt["actors"]
    warehouse = receipt["warehouse"]["entries"]
    sizes = {pid: int(row["carry_size"]) for pid, row in model.products.items()}
    capacity = Counter()
    jobs = {}
    scheduled = Counter()
    seen_ids = set()

    def claim(job, where):
        key = job["job_id"]
        assert key not in seen_ids and job["quantity"] == int(job["quantity"]) > 0
        assert job["capacity_used"] == job["quantity"] * sizes[job["product_id"]]
        near(job["reserved_goods"], job["quantity"] * job["goods_unit_price"], (day, key))
        near(job["reserved_reward"], job["reward"], (day, key))
        assert job["goods_payer"] == ["city_private", job["destination_city"], ""]
        payer = job["destination_city"] if job["order_origin"] == "purchase" else job["source_city"]
        assert job["reward_payer"] == ["city_private", payer, ""]
        seen_ids.add(key)
        jobs[key] = where
        scheduled[job["destination_city"], job["product_id"], "confirmed"] += job["quantity"]

    for npc in actors:
        assert npc["cap"] == 30 and all(q == int(q) and q >= 0 for q in npc["cargo"].values())
        assert sum(q * sizes[pid] for pid, q in npc["cargo"].items()) <= npc["cap"]
        movement = npc.get("carrier_job", {})
        if npc["enroute"]:
            assert npc["arrival_day"] > day and npc["city"] != npc["dest"]
        if movement:
            assert npc["enroute"] and movement["source_city"] == npc["city"]
            assert movement["destination_city"] == npc["dest"]
            assert movement["arrival_day"] == movement["departure_day"] + movement["days"] == npc["arrival_day"]
            if movement.get("hub") == npc["dest"]:
                entry = warehouse[str(movement["jobs"][0]["storage_id"])]
                assert entry["kind"] == "reservation" and entry["relay_job_id"] == movement["jobs"][0]["job_id"]
            by_pid = {}
            for job in job_list(movement):
                claim(job, npc["id"])
                assert job["product_id"] not in by_pid
                by_pid[job["product_id"]] = job["quantity"]
            assert all(npc["cargo"].get(pid) == quantity for pid, quantity in by_pid.items())
            assert all(q == by_pid.get(pid, 0) for pid, q in npc["cargo"].items())
        elif npc["role"] == "profit" and npc["enroute"]:
            for pid, q in npc["cargo"].items():
                scheduled[npc["dest"], pid, "provisional"] += q
    for entry in warehouse.values():
        capacity[entry["city"]] += entry["qty"] * sizes[entry["pid"]]
        assert entry["kind"] in ("relay", "reservation")
        if entry["kind"] == "relay":
            claim(entry["job"], entry["id"])
            assert entry["qty"] == entry["job"]["quantity"]
    for city, used in capacity.items():
        assert used <= int(model.warehouse[city]["capacity"])
    actual = Counter()
    for row in receipt["arrivals"]:
        actual[row["dst"], row["product"], row["kind"]] += row["qty"]
        if row["kind"] == "confirmed":
            owner = row.get("actor", row.get("storage_id"))
            assert jobs[row["job_id"]] == owner
    assert scheduled == actual, day


def check_forecast(model, receipt, core_stock, mids, household, production, first_due):
    day = receipt["day"]
    planned = model.household.price_plans(mids)
    living = model.household.quantities(planned)
    deferred, maintenance, incoming = Counter(), Counter(), Counter()
    fresh = {pid for pid, row in model.products.items() if row["decay_review"] == "H"}
    for key, (base, use, _, shares) in planned.items():
        city, group, _ = key
        policy = model.household.policy[group]
        remaining = household.deferred.get(key, 0.0)
        for index in range(5):
            eligible = min(base * policy["cap_days"], remaining - remaining * policy["decay_daily"])
            repaid = min(eligible, use * policy["repay_daily_ratio"])
            remaining = eligible - repaid
            for pid, share in shares.items():
                if index < 2 or pid not in fresh:
                    deferred[city, pid] += repaid * share / model.household.k[pid]
    for key, (_, city, pid, required, period) in model.production.maintenance.items():
        first = first_due[key]
        horizon = 2 if pid in fresh else 5
        active = day >= first
        new_due = day + period - (day - first) % period if active else first
        opening_claim = max(0.0, required - production.cycle_used[key]) if active and new_due > day + 1 else 0.0
        requested = required * sum((d - first) % period == 0 and d >= first for d in range(day + 1, day + horizon + 1))
        maintenance[city, pid] += opening_claim + requested
    for row in receipt["arrivals_before"]:
        incoming[row["dst"], row["product"], row["kind"]] += row["qty"]
    forecast = flat(receipt["forecast"])
    assert len(forecast) == 24 * 82
    for pair, row in forecast.items():
        cid, pid = pair
        nominal = model.nominal[pair]
        industrial = model.production.nominal.get(pair, {})
        horizon = 2 if pid in fresh else 5
        supplement = industrial.get("supplement_daily", 0.0)
        services = math.fsum(q for kind, q in model.claims.get(pair, {}).values() if kind == "business")
        p = (living[pair] + nominal["i"] + supplement + services + nominal["p"]) * horizon + deferred[pair] + maintenance[pair]
        supply = nominal["s"] * horizon
        net = max(0.0, p - supply)
        target = nominal["target"]
        keep = max(target, net)
        replenish = max(.8 * target, net)
        stock = core_stock.get(pair, 0.0)
        confirmed, provisional = (incoming[cid, pid, kind] for kind in ("confirmed", "provisional"))
        need = max(0.0, replenish - stock - confirmed - provisional)
        surplus = max(0.0, stock - keep)
        expected = dict(h=horizon, P=p, S=supply, T=target, N=net, replenishment_target=replenish,
                        source_protection_target=keep, acceptance_target=keep, net_requirement=net,
                        household_daily_average=living[pair], industry_max_input=nominal["i"], repayment=deferred[pair],
                        maintenance=maintenance[pair], supplement_daily=supplement, business_daily=services,
                        public_daily=nominal["p"], stock=stock, incoming_confirmed=confirmed, incoming_provisional=provisional,
                        incoming_total=confirmed + provisional, additional_need=need, exportable_surplus=surplus)
        for field, value in expected.items():
            near(row[field], value, (day, pair, field))
        assert row["registered"] == (pair in core_stock)
        for integer, raw in (("buy_floor", "additional_need"), ("sell_floor", "exportable_surplus")):
            amount = row[raw]
            # Godot 4.3 JSON can round an immediately sub-integer Float64
            # to the integer. The T1 fixture tests its exact floor in-engine.
            assert row[integer] in {math.floor(amount), math.floor(math.nextafter(amount, -math.inf))}, (day, pair, integer)
            assert row[integer] >= 0
    return forecast


def check_legs(receipt, previous):
    given = receipt["funds"]
    account = Counter(previous)
    table_near(receipt["funds_before_land"], previous, "open G", TOL)
    for index, event in enumerate(receipt["events"], 1):
        assert (event["day"], event["sequence"], event["phase"]) == (receipt["day"], index, "land")
        if event["type"] != "settlement":
            continue
        debit = Counter()
        credit = Counter()
        for src, dst, amount, reason in event["legs"]:
            assert reason and math.isfinite(amount) and amount >= 0
            assert src[0] in ("city_private", "city_public", "escrow", "npc")
            assert dst[0] in ("city_private", "city_public", "escrow", "npc")
            debit["/".join(src)] += amount
            credit["/".join(dst)] += amount
        for key in debit:
            assert account[key] + TOL >= debit[key], (receipt["day"], key, account[key], debit[key])
        account.subtract(debit)
        account.update(credit)
    assert all(q >= 0 and math.isfinite(q) for q in given.values())
    return table_near(account, given, (receipt["day"], "G"), TOL)


def check_logistics(receipt, core_stock, previous_custody, previous_funds, forecast, order_history, totals, metrics, paid):
    day = receipt["day"]
    moves = Counter(core_stock)
    new_registrations = {}
    orders_today = {}
    for event in receipt["events"]:
        kind = event["type"]
        totals[kind] += 1
        if kind == "order_allocate":
            for side in ("buy", "sell"):
                if event[f"{side}_qty"]:
                    key = event["dst" if side == "buy" else "src"], event["product"], side
                    assert math.floor(event[f"{side}_qty"]) == event[f"{side}_qty"] > 0
                    assert orders_today[key] == event[f"{side}_id"]
        elif kind in ("order_issue", "order_update", "order_shrink", "order_cancel"):
            row = event["order"]
            key = (row["city_id"], row["product_id"], row["order_type"])
            if kind == "order_cancel":
                assert key in order_history and order_history[key] == row["order_id"]
                continue
            assert row["order_id"] == order_history.get(key, row["order_id"])
            expected = forecast[key[:2]]
            side = "buy" if expected["buy_floor"] > 0 else "sell"
            assert side == key[2] and row["desired_qty"] == expected[f"{side}_floor"]
            orders_today[key] = row["order_id"]
        elif kind == "market_register":
            pair = event["city"], event["product"]
            assert pair not in core_stock and pair not in new_registrations
            new_registrations[pair] = event["qty"]
        elif kind == "market_inflow":
            moves[event["city"], event["product"]] += event["qty"]
        elif kind == "profit_depart":
            assert event["arrival_day"] > day and event["departure_day"] == day
            moves[event["src"], event["product"]] -= event["qty"]
        elif kind == "carrier_depart":
            movement = event["movement"]
            assert movement["arrival_day"] == day + movement["days"] > day
            payment = movement.get("recirculation_travel")
            if payment:
                metrics["carrier_quote"] += payment["quoted"]
                metrics["carrier_paid"] += payment["paid"]
                metrics["carrier_exempt"] += payment["quoted"] - payment["paid"]
                if paid:
                    near(payment["quoted"], payment["paid"], (day, "paid"))
            jobs = job_list(movement)
            totals["multi_depart"] += len(jobs) > 1
            totals["empty_depart"] += movement["movement_kind"] == "empty"
            for job in jobs:
                if not job.get("relayed"):
                    moves[job["source_city"], job["product_id"]] -= job["quantity"]
                    totals[f"{job['order_origin']}_jobs"] += 1
                if "hub" in job:
                    totals["relay_job_legs"] += 1
        elif kind == "carrier_arrive":
            movement = event["movement"]
            if movement.get("hub") != movement["destination_city"]:
                totals["delivered_qty"] += sum(job["quantity"] for job in job_list(movement))
    end_stock = {pair: row["qty"] for pair, row in flat(receipt["market_final"]).items()}
    assert end_stock.keys() == core_stock.keys() | new_registrations.keys()
    error = table_near(moves, end_stock, (day, "land market"), TOL)
    all_core = quantities(core_stock, *previous_custody)
    all_final = quantities(end_stock, receipt["actors"], receipt["warehouse"])
    error = max(error, table_near(all_core, all_final, (day, "land custody"), TOL))
    for key, row in receipt["orders"]["orders"].items():
        order_key = row["city_id"], row["product_id"], row["order_type"]
        assert key == "/".join(order_key) and orders_today[order_key] == row["order_id"]
        assert 0 < row["open_qty"] == row["desired_qty"] - row.get("allocated_today", 0)
    return end_stock, new_registrations, max(error, check_legs(receipt, previous_funds))


def audit(folder, label):
    start = perf_counter()
    path = folder / f"{label}.jsonl"
    price.assert_log(folder, label)
    data = price.read_trace(path)
    hdr = next(data)
    model = market.Definition()
    initial = hdr["initial"]
    core = initial["core"]
    assert hdr["source_kind"] == "land_trial" and hdr["observation_schema"] == 2 and initial["schema"] == 3
    check_hdr = {**hdr, "initial": core}
    market.initial_audit(model, check_hdr, schema=2)
    old = {p: row["qty"] for p, row in flat(core["stock"]).items()}
    mids = flat(core["price"])
    classes = price.price_classes(model)
    ema = {p: row["ema"] for p, row in flat(core["price_state"]["rows"]).items()}
    history = {p: deque([(119, mid)], maxlen=60) for p, mid in mids.items()}
    registered = dict.fromkeys(old, 119)
    previous_funds = balances(core["funds"], initial["actors"], initial["warehouse"])
    previous_custody = initial["actors"], initial["warehouse"]
    expected_total = 94700 if initial["actors"] else 92900
    production = market.ProductionAudit(model.production)
    household = market.HouseholdAudit(model.household)
    first_due = model.first_due("phased_v1")
    items, diagnostics = defaultdict(Counter), defaultdict(Counter)
    errors, totals, metrics, order_history = Counter(), Counter(), Counter(), {}
    checkpoints, hashes, core_hashes = {}, [], []
    for day in range(120, 120 + hdr["days"]):
        receipt = next(data)
        assert (receipt["day"], receipt["phase"]) == (day, "after_land_commit")
        near(math.fsum(receipt["funds"].values()), expected_total, day, TOL)
        hashes.append(receipt["digest"])
        core_hashes.append(receipt["core_digest"])
        if hdr["level"] == "off":
            continue
        production.closing = old.copy()
        core_stock, err = market.audit_day(model, receipt["core"], old, production, household, first_due, items, mids)
        errors["core"] = max(errors["core"], err)
        price.check_prices(model, receipt["core"], core_stock, mids, ema, history, .25, classes, diagnostics)
        forecast = check_forecast(model, receipt, core_stock, mids, household, production, first_due)
        audit_custody(model, day, receipt)
        old, added, err = check_logistics(receipt, core_stock, previous_custody, previous_funds, forecast, order_history,
                                          totals, metrics, hdr["settings"]["carrier_cost_policy"] == "paid_v1")
        errors["transfer_G_or_qty"] = max(errors["transfer_G_or_qty"], err)
        for pair, qty in added.items():
            base = float(model.products[pair[1]]["base_price"])
            mids[pair] = base
            t = model.nominal[pair]["target"]
            ema[pair] = price.pressure(qty, t, .25)[0]
            history[pair] = deque([(day, base)], maxlen=60)
            registered[pair] = day
        for pair, row in flat(receipt["market_final"]).items():
            near(row["mid"], mids[pair], (day, pair, "final mid"))
            spread = .10 + .10 * ema[pair]
            near(row["ask"], max(1, mids[pair] * (1 + spread / 2)), (day, pair, "final ask"))
            near(row["bid"], max(1, mids[pair] * (1 - spread / 2)), (day, pair, "final bid"))
            assert row["registered_day"] == registered[pair]
        order_history = {(o["city_id"], o["product_id"], o["order_type"]): o["order_id"] for o in receipt["orders"]["orders"].values()}
        previous_funds = receipt["funds"]
        previous_custody = receipt["actors"], receipt["warehouse"]
        totals["wait_actor_days"] += len(receipt["waits"])
        totals["search_intent_actor_days"] += len(receipt["search"]["intents"])
        totals["relay_storage_days"] += sum(e["kind"] == "relay" for e in receipt["warehouse"]["entries"].values())
        if day in (239, 479):
            checkpoints[day] = dict(markets=len(old), stocks=market.totals(model, old), counts=dict(totals),
                                    values=dict(metrics), order_open=len(order_history),
                                    labor_unmet=math.fsum(v["unmet"] for v in household.history.values()),
                                    equipment_under_one=sum(status[-1] < 1 - 1e-9 for status in production.equipment.values()))
            out = folder / "aggregate"
            out.mkdir(exist_ok=True)
            market.save_aggregate(out, label, day - 119, model, items, household, production)
    last = next(data)
    assert next(data, None) is None
    if hdr["level"] != "off":
        final = last["final"]
        assert final["actors"] == previous_custody[0] and final["warehouse"] == previous_custody[1]
        table_near(balances(final["core"]["funds"], *previous_custody), previous_funds, "final funds", TOL)
        state_price = flat(final["core"]["price_state"]["rows"])
        table_near(flat(final["core"]["price"]), mids, "final mid")
        for pair in mids:
            assert state_price[pair]["history"] == {str(d): v for d, v in history[pair]}
            near(state_price[pair]["ema"], ema[pair], ("final EMA", pair))
    print(json.dumps(dict(run=label, checkpoints=checkpoints, errors=errors, bytes=path.stat().st_size,
                          engine_s=last["elapsed_usec"] / 1e6, checker_s=round(perf_counter() - start, 3))), flush=True)
    return hashes, core_hashes, last


def prior(folder, old, new):
    streams = [price.read_trace(folder / f"{label}.jsonl") for label in (old, new)]
    for label in (old, new):
        price.assert_log(folder, label)
    assert next(streams[0]) == next(streams[1])
    hashes = []
    for a, b in zip(*streams, strict=True):
        a.pop("elapsed_usec", None)
        b.pop("elapsed_usec", None)
        assert a == b, (old, a.get("day"), a.get("digest"), b.get("digest"))
        if "digest" in a:
            hashes.append(a["digest"])
    assert len(hashes) == 360
    return hashes, a


def verify(folder):
    reference, baseline = prior(folder, "base-local", "local")
    prior(folder, "base-fixed", "fixed")
    results = {name: audit(folder, name) for name in ("observe", "direct", "paid", "exempt", "paid-off", "paid-restored")}
    assert results["observe"][1] == reference[:120]
    assert all(run[2]["rng"] == baseline["rng"] for run in results.values())
    paid = results["paid"]
    for label in ("paid-off", "paid-restored"):
        assert paid[:2] == results[label][:2] and paid[2]["final"] == results[label][2]["final"], label
    print("D-2b exact off/core/detail/restored, observe and baseline hashes verified.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--label")
    parser.add_argument("--legacy", action="store_true")
    args = parser.parse_args()
    if args.legacy:
        market.legacy.BASE = BASE
        for label in market.legacy.RUNS:
            price.assert_log(args.folder, label)
        market.legacy.verify(args.folder)
    elif args.label:
        audit(args.folder, args.label)
    else:
        verify(args.folder)


if __name__ == "__main__":
    main()
