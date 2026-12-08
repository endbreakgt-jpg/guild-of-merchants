"""Independent D-2c forecast, order, state, and settlement verification."""
import argparse
import json
import math
from collections import Counter, defaultdict, deque
from pathlib import Path
from time import perf_counter

import gom_c02c_d2b_land_check as land
from gom_c02c_d2c_opportunity import analyze, fixture

market, price, flat, near = land.market, land.price, land.flat, land.near
TOL = 1e-6


def distances(header):
    cities = sorted(header["cities"])
    result = {(city, city): 0 for city in cities}
    for r in header["routes"]:
        result[r["from"], r["to"]] = result[r["to"], r["from"]] = r["days"]
    for via in cities:
        for src in cities:
            for dst in cities:
                total = result.get((src, via), math.inf) + result.get((via, dst), math.inf)
                if total < result.get((src, dst), math.inf):
                    result[src, dst] = total
    return result


def dated_events(model, plans, household, production, first_due, day, horizon):
    repay, maintenance = defaultdict(Counter), defaultdict(Counter)
    for (city, group, tier), (base, use, _, shares) in plans.items():
        policy = model.household.policy[group]
        balance = household.deferred.get((city, group, tier), 0.0)
        for offset in range(1, horizon + 1):
            eligible = min(base * policy["cap_days"], balance * (1 - policy["decay_daily"]))
            pay = min(eligible, use * policy["repay_daily_ratio"])
            balance = eligible - pay
            if pay <= 0:
                break
            for pid, share in shares.items():
                repay[city, pid][offset] += pay * share / model.household.k[pid]
    for key, (_, city, pid, amount, period) in model.production.maintenance.items():
        first = first_due[key]
        active = day >= first
        due = day + period - (day - first) % period if active else first
        if active and due > day + 1:
            maintenance[city, pid][1] += max(0, amount - production.cycle_used[key])
        for date in range(due, day + horizon + 1, period):
            maintenance[city, pid][date - day] += amount
    return repay, maintenance


def verify_events(observed, expected, identity):
    actual = {int(offset): amount for offset, amount in observed.items()}
    for key in actual.keys() | expected.keys():
        near(actual.get(key, 0), expected.get(key, 0), (*identity, key), TOL)


def expected_lead(pair, forecast, dist, cities, max_capacity):
    city, pid = pair
    result = []
    if max_capacity:
        for source in cities:
            if source == city or (source, city) not in dist:
                continue
            row = forecast[source, pid]
            if not row["registered"]:
                continue
            if math.floor(max(0, row["stock"] - row["acceptance_target"])) >= 1:
                result.append((0, dist[source, city], source))
            if max(0, row["S"] - row["P"]) >= 1:
                result.append((1, dist[source, city], source))
    if not result:
        return dict(L=forecast[pair]["h"], kind="unknown", source=None, days=None)
    kind, distance, source = min(result)
    return dict(L=distance + 1, kind=("stock", "structural")[kind], source=source, days=distance)


def integer_boundary(actual, value, label):
    assert actual in {math.floor(value), math.floor(math.nextafter(value, -math.inf))} and actual >= 0, label


def compare_forecasts(model, report, core_stock, mids, household, production, due, header, dist):
    settings = header["settings"]
    mode = settings["order_quantity_policy"]
    baseline = mode == "floor_v1"
    if baseline:
        return land.check_forecast(model, report, core_stock, mids, household, production, due)
    forecast = flat(report["forecast"])
    floor_reference = defaultdict(dict)
    for (city, pid), row in forecast.items():
        base = {**row}
        net = max(0, row["P"] - row["S"])
        base["source_protection_target"] = max(row["T"], net)
        base["additional_need"] = max(0, max(.8 * row["T"], net) - row["stock"] - row["incoming_total"])
        base["buy_floor"] = math.floor(base["additional_need"])
        base["exportable_surplus"] = max(0, row["stock"] - base["source_protection_target"])
        base["sell_floor"] = math.floor(base["exportable_surplus"])
        floor_reference[city][pid] = base
    land.check_forecast(model, report | {"forecast": floor_reference}, core_stock, mids, household, production, due)
    date = report["day"]
    horizon = max(90 if mode in ("reorder_lot_v1", "durable90_v1") else 30 if mode == "durable30_v1" else 5,
                  max(dist.values()) + 6 if mode.startswith("reorder") else 0)
    plans = model.household.price_plans(mids)
    repay, maintenance = dated_events(model, plans, household, production, due, date, horizon)
    incoming = defaultdict(list)
    for entry in report["arrivals_before"]:
        if entry["kind"] == "confirmed":
            incoming[entry["dst"], entry["product"]].append(entry)
    for pair, row in forecast.items():
        city, pid = pair
        identity = date, city, pid
        decision = row["comparison"]
        obs = decision["decision"]
        profile = decision["profile"]
        assert (profile["day"], profile["horizon"]) == (date, horizon)
        verify_events(profile["maintenance"], maintenance[pair], identity)
        verify_events(profile["repayment"], repay[pair], identity)
        daily = sum(row[k] for k in ("household_daily_average", "industry_max_input", "supplement_daily", "business_daily", "public_daily"))
        supply = model.nominal[pair]["s"]
        near(profile["daily_demand"], daily, identity)
        near(profile["daily_supply"], supply, identity)
        fresh = row["h"] == 2
        lot_horizon = 30 if mode == "durable30_v1" else 90
        lot_possible = mode != "reorder_floor_v1" and not fresh
        long_total = daily * lot_horizon + sum(x for k, x in maintenance[pair].items() if k <= lot_horizon) \
            + sum(x for k, x in repay[pair].items() if k <= lot_horizon)
        long_net = max(0, long_total - supply * lot_horizon)
        lot_eligible = lot_possible and long_total > 0 and long_net >= 1
        if lot_possible:
            near(decision["long_net"], long_net, identity)
        if lot_possible and abs(long_net - 1) <= 1e-12:
            lot_eligible = decision["lot_eligible"]
        assert decision["lot_eligible"] == lot_eligible, identity
        protection = max(row["T"], row["N"], 1 if lot_eligible else 0)
        near(row["source_protection_target"], protection, identity)
        surplus = max(0, row["stock"] - protection)
        near(row["exportable_surplus"], surplus, identity)
        integer_boundary(row["sell_floor"], row["exportable_surplus"], identity)
        need = max(0, .8 * row["T"] - row["stock"] - row["incoming_total"], row["N"] - row["stock"] - row["incoming_total"])
        incoming_limit = row["incoming_total"]
        if mode.startswith("reorder"):
            lead = expected_lead(pair, forecast, dist, header["cities"], int(model.products[pid]["carry_size"]) <= 30)
            assert decision["lead"] == lead, (identity, decision["lead"], lead)
            L = lead["L"]
            W = 1 if fresh else max(1, min(5, L))
            safety = 0 if fresh else max(0.0, daily - supply)
            cumulative, balance = [], 0.0
            for offset in range(1, L + W + 1):
                balance += daily - supply + maintenance[pair][offset] + repay[pair][offset]
                cumulative.append(balance)
            rop, target = safety + max(0, *cumulative[:L]), safety + max(0, *cumulative)
            near(decision["ROP"], rop, identity)
            near(decision["U"], target, identity)
            near(decision["safe"], safety, identity)
            assert decision["W"] == W
            dates = Counter()
            unknown = 0
            for scheduled in incoming[pair]:
                eta = scheduled["eta"]
                if eta is not None:
                    dates[eta] += scheduled["qty"]
                if eta is None or eta < date:
                    unknown += scheduled["qty"]
            expected_dated = {str(k): v for k, v in dates.items()}
            assert obs["confirmed_dated"] == expected_dated and obs["unknown_or_overdue"] == unknown
            outside = sum(q for k, q in dates.items() if k > date + L + W)
            assert obs["outside_window"] == outside and obs["today_ending"] == dates[date]
            if settings["arrival_policy"] == "legacy_total":
                projected = [v - row["incoming_total"] for v in cumulative]
                ending = row["incoming_total"]
            else:
                projected = [v - sum(q for k, q in dates.items() if date <= k < date + t)
                             for t, v in enumerate(cumulative, 1)]
                ending = sum(q for k, q in dates.items() if date <= k <= date + L + W) + unknown
                incoming_limit = row["incoming_confirmed"]
            trigger = safety + max(0, *projected[:L])
            reached = target > safety and row["stock"] <= trigger
            if abs(row["stock"] - trigger) <= 1e-12 or abs(target - safety) <= 1e-12:
                reached = obs["reached"]
            assert obs["reached"] == reached
            request = max(0, safety + max(0, *projected) - row["stock"]) if reached else 0
            cap = max(0, target - row["stock"] - ending)
            near(obs["raw_need"], request, identity)
            near(obs["end_cap"], cap, identity)
            need = min(request, cap)
        near(row["additional_need"], need, identity)
        integer_boundary(row["buy_floor"], row["additional_need"], identity)
        lot = lot_eligible and row["buy_floor"] == 0 and row["additional_need"] > 0 and row["stock"] + incoming_limit < 1
        expected = 1 if lot else row["buy_floor"]
        assert row["buy_qty"] == expected == obs["buy_qty"] and obs["sell_qty"] == row["sell_floor"], identity
        assert (obs["reason"] == "durable_lot") == lot
    return {pair: {**row, "buy_floor": row["buy_qty"]} for pair, row in forecast.items()}


def audit(path):
    start = perf_counter()
    data = price.read_trace(path)
    header = next(data)
    assert header["observation_schema"] == 3 and header["level"] in ("core", "detail")
    model = market.Definition()
    initial = header["initial"]
    core = initial["core"]
    # Ports/depots are unchanged parts of the reference model.
    ports = {c: {"port_level": int(row["port_level"])} for c, row in model.ports.items()}
    warehouses = {c: {"capacity": int(row["capacity"])} for c, row in model.warehouse.items()}
    check_header = dict(header, initial=core, ports=header.get("ports", ports), warehouses=header.get("warehouses", warehouses))
    market.initial_audit(model, check_header, schema=2)
    dist = distances(header)
    mids = flat(core["price"])
    old = {pair: row["qty"] for pair, row in flat(core["stock"]).items()}
    ema = {pair: row["ema"] for pair, row in flat(core["price_state"]["rows"]).items()}
    hist = {pair: deque([(119, mid)], maxlen=60) for pair, mid in mids.items()}
    registered = dict.fromkeys(old, 119)
    custody = initial["actors"], initial["warehouse"]
    funds = land.balances(core["funds"], *custody)
    house = market.HouseholdAudit(model.household)
    prod = market.ProductionAudit(model.production)
    classes = price.price_classes(model)
    first = model.first_due("phased_v1")
    items, diagnostics = defaultdict(Counter), defaultdict(Counter)
    demand = Counter()
    totals, metrics, errors, last_orders = Counter(), Counter(), Counter(), {}
    scopes = {}
    for day in range(120, 120 + header["days"]):
        receipt = next(data)
        assert (receipt["day"], receipt["phase"]) == (day, "after_land_commit")
        near(math.fsum(receipt["funds"].values()), 94700, day, TOL)
        prod.closing = old.copy()
        core_stock, residual = market.audit_day(model, receipt["core"], old, prod, house, first, items, mids)
        errors["core"] = max(errors["core"], residual)
        price.check_prices(model, receipt["core"], core_stock, mids, ema, hist, .25, classes, diagnostics)
        forecast = compare_forecasts(model, receipt, core_stock, mids, house, prod, first, header, dist)
        land.audit_custody(model, day, receipt)
        old, added, residual = land.check_logistics(receipt, core_stock, custody, funds, forecast, last_orders, totals, metrics, True)
        errors["land"] = max(errors["land"], residual)
        for pair, qty in added.items():
            base = float(model.products[pair[1]]["base_price"])
            mids[pair] = base
            ema[pair] = price.pressure(qty, model.nominal[pair]["target"], .25)[0]
            hist[pair] = deque([(day, base)], maxlen=60)
            registered[pair] = day
        for pair, row in flat(receipt["market_final"]).items():
            assert row["registered_day"] == registered[pair], (day, pair)
            near(row["mid"], mids[pair], (day, pair, "mid"))
            spread = .10 + .10 * ema[pair]
            near(row["bid"], max(1, mids[pair] * (1 - spread / 2)), (day, pair, "bid"))
            near(row["ask"], max(1, mids[pair] * (1 + spread / 2)), (day, pair, "ask"))
        last_orders = {(o["city_id"], o["product_id"], o["order_type"]): o["order_id"] for o in receipt["orders"]["orders"].values()}
        funds = receipt["funds"]
        custody = receipt["actors"], receipt["warehouse"]
        demand.update(low_frequency_empty=sum(row["stock"] < 1 and row.get("comparison", {}).get("lot_eligible", False)
                                              for row in forecast.values()),
                      undated_jobs=sum(r["kind"] == "confirmed" and r["eta"] is None for r in receipt["arrivals"]))
        if day in (239, 479):
            scopes[day] = dict(counts=dict(totals), demand=dict(demand), money=dict(metrics), markets=len(old),
                               equipment_under_one=sum(row[-1] < 1 - 1e-9 for row in prod.equipment.values()))
            out = path.parent / "aggregate"
            out.mkdir(exist_ok=True)
            market.save_aggregate(out, path.stem, day - 119, model, items, house, prod)
    end = next(data)
    assert next(data, None) is None
    final = end["final"]
    assert final["actors"] == custody[0] and final["warehouse"] == custody[1]
    market.table_near(land.balances(final["core"]["funds"], *custody), funds, "final funds", TOL)
    market.table_near(flat(final["core"]["price"]), mids, "final prices", TOL)
    market.table_near({pair: m["qty"] for pair, m in flat(final["core"]["stock"]).items()}, old, "final stock", TOL)
    for pair, state in flat(final["core"]["price_state"]["rows"]).items():
        assert state["history"] == {str(d): p for d, p in hist[pair]}
        near(state["ema"], ema[pair], (pair, "EMA"))
    return dict(bytes=path.stat().st_size, errors=errors, checkpoints=scopes, engine_s=end["elapsed_usec"] / 1e6,
                audit_s=round(perf_counter() - start, 2), rng=end["rng"])


def compare_states(paths):
    streams = [price.read_trace(p) for p in paths]
    headers = [next(s) for s in streams]
    reference = headers[0]
    reference_settings = {"order_quantity_policy": "floor_v1", "arrival_policy": "policy_default", **reference["settings"]}
    for header in headers[1:]:
        settings = {"order_quantity_policy": "floor_v1", "arrival_policy": "policy_default", **header["settings"]}
        assert settings == reference_settings
        for field in ("source_kind", "products", "cities", "routes", "nominal", "price_parameters", "initial"):
            assert header[field] == reference[field], field
    count = min(h["days"] for h in headers)
    for day in range(120, 120 + count):
        rows = [next(s) for s in streams]
        for row in rows:
            assert row["day"] == day
            assert (row["digest"], row["core_digest"]) == (rows[0]["digest"], rows[0]["core_digest"]), (day, row["digest"])
    footers = []
    for stream, header in zip(streams, headers, strict=True):
        for _ in range(header["days"] - count):
            next(stream)
        footers.append(next(stream))
        assert next(stream, None) is None
    comparable = [footer for header, footer in zip(headers, footers, strict=True) if header["days"] == count]
    assert all(row["rng"] == comparable[0]["rng"] for row in comparable)
    assert all(row["final"] == comparable[0]["final"] for row in comparable)
    return dict(days=count, rng=comparable[0]["rng"], identical_final_states=len(comparable))


def detail_counts(header, row):
    counts = Counter()
    reasons = Counter()
    groups = defaultdict(Counter)
    for item in flat(row["forecast"]).values():
        counts["buy_pairs"] += item.get("buy_qty", item["buy_floor"]) > 0
        counts["sell_pairs"] += item["sell_floor"] > 0
        if "comparison" in item:
            reason = item["comparison"]["decision"]["reason"]
            reasons[reason] += 1
            counts["lots"] += reason == "durable_lot"
    counts["equipment_under_one"] = sum(v < 1 - 1e-9 for v in row["core"]["industry"]["equipment"].values())
    for fields in row["core"]["household"]["classes"]:
        key = fields[0].split(":", 1)[1]
        groups[key].update(desired=fields[2], unmet=fields[6])
    for event in row["events"]:
        kind = event["type"]
        if kind in ("carrier_depart", "carrier_arrive"):
            move = event["movement"]
            jobs = land.job_list(move)
            if kind == "carrier_depart":
                counts["paid_G"] += move.get("recirculation_travel", {}).get("paid", 0)
                counts["empty_legs"] += move["movement_kind"] == "empty"
                for job in jobs:
                    counts["capacity_days"] += job["quantity"] * header["products"][job["product_id"]]["size"] * move["days"]
                    counts["job_depart"] += not job.get("relayed", False)
            elif move.get("hub") != move["destination_city"]:
                counts["job_deliver"] += len(jobs)
        elif kind in ("profit_depart", "profit_sale"):
            counts[kind] += 1
        elif kind == "market_register":
            counts["new_market"] += 1
    return counts, groups, reasons


def summary(path):
    rows = price.read_trace(path)
    header = next(rows)
    totals, groups, rejects, reasons = Counter(), defaultdict(Counter), Counter(), Counter()
    report = {}
    for day in range(120, 120 + header["days"]):
        row = next(rows)
        assert row["day"] == day and row["phase"] == "after_land_commit"
        near(math.fsum(row["funds"].values()), 94700, day, TOL)
        if "counts" in row:
            counts, living, reason = row["counts"], row["group"], row["reasons"]
        else:
            counts, living, reason = detail_counts(header, row)
        totals.update(counts)
        for group, values in living.items():
            groups[group].update(values)
        reasons.update(reason)
        rejects.update(row["rejects"])
        if day in (239, 479):
            report[day] = dict(sums=dict(totals), groups={k: dict(v) for k, v in groups.items()}, rejects=dict(rejects),
                               reasons=dict(reasons), markets=sum(map(len, row["market_final"].values())))
    end = next(rows)
    assert next(rows, None) is None
    return dict(bytes=path.stat().st_size, windows=report, engine_s=end["elapsed_usec"] / 1e6, rng=end["rng"])


def diagnostics(path):
    """Count recorded workload and market indicators by cumulative run window."""
    rows = price.read_trace(path)
    header = next(rows)
    assert header["level"] in ("core", "detail")
    parameters = header["price_parameters"]
    counts, jobs_by_delay, lead_kinds = Counter(), Counter(), Counter()
    report, stock_streak = {}, {}
    previous_equipment = None
    for day in range(120, 120 + header["days"]):
        row = next(rows)
        assert row["day"] == day
        core = row["core"]
        equipment = core["industry"]["equipment"]
        if previous_equipment is not None:
            counts["equipment_recovered_days"] += sum(val > previous_equipment[key] + TOL for key, val in equipment.items())
            counts["equipment_declined_days"] += sum(val < previous_equipment[key] - TOL for key, val in equipment.items())
        previous_equipment = equipment
        counts["substituted_lot_records"] += sum(lot[4] != lot[5] for lot in core["household"]["lots"])
        counts["repayment_product_days"] += len(flat(core["household"]["repayment"]))
        for arrival in row["arrivals"]:
            counts[arrival["kind"] + "_record_days"] += 1
            counts["undated_confirmed_record_days"] += arrival["kind"] == "confirmed" and arrival["eta"] is None
        for order in row["orders"]["orders"].values():
            if order["state"] == "OPEN":
                counts["open_order_days"] += 1
                counts["open_age_days_sum"] += day - order["created_day"]
                counts["open_with_funds_blocks_days"] += order["funds_blocks"] > 0
        for pair, forecast in flat(row["forecast"]).items():
            comparison = forecast.get("comparison")
            if comparison and comparison["lead"]:
                lead_kinds[comparison["lead"]["kind"]] += 1
            if comparison and comparison["lot_eligible"] and forecast["stock"] < 1 - TOL:
                stock_streak[pair] = stock_streak.get(pair, 0) + 1
                counts["longest_eligible_below_one"] = max(counts["longest_eligible_below_one"], stock_streak[pair])
            else:
                stock_streak.pop(pair, None)
        for (_, product), price_row in flat(core["prices"]).items():
            base = header["products"][product]["base"]
            counts["mid_changed_days"] += abs(price_row["mid"] - price_row["opening_mid"]) > TOL
            counts["mid_on_bound_days"] += any(abs(price_row["mid"] - base * parameters[key]) <= TOL
                                               for key in ("min_ratio", "max_ratio"))
        inflows, departures = set(), set()
        for event in row["events"]:
            kind = event["type"]
            if kind == "market_inflow":
                inflows.add((event["city"], event["product"]))
            elif kind in ("order_allocate", "profit_depart"):
                departures.add((event["src"], event["product"]))
            elif kind == "carrier_arrive":
                movement = event["movement"]
                if movement.get("hub") != movement["destination_city"]:
                    for job in land.job_list(movement):
                        jobs_by_delay[day - job["accepted_day"]] += 1
        counts["receipt_and_dispatch_pair_days"] += len(inflows & departures)
        counts["closing_over_target_pair_days"] += sum(m["qty"] > m["target"] + TOL for m in flat(row["market_final"]).values())
        if day in (239, 479):
            report[day] = dict(counts=counts.copy(), delivery_days=jobs_by_delay.copy(),
                               lead_kinds=lead_kinds.copy() if lead_kinds else None)
    end = next(rows)
    assert "final" in end and next(rows, None) is None
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("audit", "compare", "summary", "diagnostics", "opportunity"))
    parser.add_argument("paths", type=Path, nargs="+")
    parser.add_argument("--days", type=int, help="prefix limit for the opportunity analysis")
    args = parser.parse_args()
    fixture()
    if args.days is not None and args.mode != "opportunity":
        parser.error("--days applies to opportunity analysis")
    if args.mode == "compare":
        result = compare_states(args.paths)
    elif args.mode == "opportunity":
        result = {path.stem: analyze(path, days=args.days) for path in args.paths}
    else:
        runner = {"audit": audit, "summary": summary, "diagnostics": diagnostics}[args.mode]
        result = {path.stem: runner(path) for path in args.paths}
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
