"""Reconcile schema 12 and compare the same world under both commission modes."""

import argparse
from collections import Counter, defaultdict
from decimal import Decimal
from itertools import groupby
import json
from pathlib import Path
from time import perf_counter

from gom_c01be52b_finance_check import read
from gom_c01be52c1_private_check import ZERO, equal, num
from gom_c01be52c3a_finite_check import verify_opening_funds
from gom_c01be53_external_diagnose import diagnose, ratio, write_rows

MARKET_IN = ("imported", "external_import", "random_supply", "emergency_supply", "other_external_in",
             "release", "industry_output", "npc_in", "water_in", "player_sell")
MARKET_OUT = ("industry_input", "market_consumed", "backlog_absorbed", "npc_out", "water_out",
              "player_buy", "external_export")
DAILY_AMOUNTS = (
    "household_today", "household_consumed", "industry_max_input", "industry_actual_input",
    "industry_unmet", "workshop_max_output", "workshop_actual_output", "base_production_today",
    "base_released_today", "base_supply_forecast", "workshop_supply_forecast", "market_target",
    "replenishment_target", "source_protection_target", "stock", "incoming_confirmed",
    "incoming_provisional", "additional_need", "exportable_surplus",
)


def verify_markets_and_logistics(folder, meta):
    """Recompute physical balances and keep the projected quantities out of the equations."""
    market_rows = groupby(read(folder, "city_product_flows_daily"), key=lambda row: row["day"])
    logistics_rows = groupby(read(folder, "logistics_demand_daily"), key=lambda row: row["day"])
    horizon = Decimal(str(meta["logistics_demand_days"]))
    fill = Decimal(str(meta["logistics_target_fill_ratio"]))
    keep = Decimal(str(meta["commission_source_keep_ratio"]))
    maxima = Counter()
    for (market_day, physical), (logistics_day, planned) in zip(market_rows, logistics_rows, strict=True):
        assert market_day == logistics_day
        live = {(r["city_id"], r["pid"]): r for r in physical}
        for row in live.values():
            added = sum(num(row, field) for field in MARKET_IN)
            removed = sum(num(row, field) for field in MARKET_OUT)
            market = num(row, "closing_market") - num(row, "opening_market") - added + removed
            buffer = num(row, "closing_buffer") - num(row, "opening_buffer") - num(row, "base_produced") + num(row, "release")
            backlog = (num(row, "closing_backlog") - num(row, "opening_backlog") - num(row, "backlog_added")
                       + sum(num(row, field) for field in ("backlog_decay", "backlog_absorbed", "deferred_repaid", "deferred_discarded")))
            for field, actual in [("market", market), ("buffer", buffer), ("backlog", backlog)]:
                equal(actual, ZERO)
                equal(actual, num(row, field + "_residual"))
                maxima[field] = max(abs(actual), maxima[field])
        keys = set()
        for row in planned:
            key = (row["city_id"], row["pid"])
            assert key not in keys, (key, logistics_day)
            keys.add(key)
            required = max(ZERO, (
                num(row, "household_daily_average") + num(row, "industry_max_input")
                - num(row, "base_supply_forecast") - num(row, "workshop_supply_forecast")) * horizon)
            target = num(row, "market_target")
            stock = num(row, "stock")
            confirmed = num(row, "incoming_confirmed")
            provisional = num(row, "incoming_provisional")
            assert min(confirmed, provisional) >= 0
            equal(required, num(row, "net_requirement"))
            equal(max(target * fill, required), num(row, "replenishment_target"))
            equal(max(target * keep, required), num(row, "source_protection_target"))
            equal(max(ZERO, num(row, "replenishment_target") - stock - confirmed - provisional),
                  num(row, "additional_need"))
            equal(max(ZERO, stock - num(row, "source_protection_target")), num(row, "exportable_surplus"))
            equal(max(ZERO, num(row, "industry_max_input") - num(row, "industry_actual_input")),
                  num(row, "industry_unmet"))
            for projected, ledger in (("stock", "closing_market"), ("base_released_today", "release"),
                                      ("household_consumed", "household_consumed"), ("industry_actual_input", "industry_input"),
                                      ("workshop_actual_output", "industry_output"), ("industry_max_input", "industry_required_full")):
                equal(num(row, projected), num(live[key], ledger) if key in live else ZERO)
        assert all(row["registered"] != "true" or key in keys for key, row in live.items())
    return {key + "_error": str(value) for key, value in maxima.items()}


def through(folder, table, stop):
    for row in read(folder, table):
        if int(row["day"]) <= stop:
            yield row


def detailed_demand(folder, stop, fill_ratio, keep_ratio):
    products = defaultdict(Counter)
    cities = defaultdict(Counter)
    world = Counter()
    prior = {}
    for row in through(folder, "logistics_demand_daily", stop):
        amounts = {field: float(row[field]) for field in DAILY_AMOUNTS}
        market = row["registered"] == "true"
        base_target = amounts["market_target"]
        required = float(row["net_requirement"])
        key = (row["city_id"], row["pid"])
        day = int(row["day"])
        previous_day, previous_forecast = prior.get(key, (day, 0))
        prior[key] = (day, amounts["base_supply_forecast"] + amounts["workshop_supply_forecast"])
        info = {**amounts, "samples":1, "registered_samples":int(market),
                "raised_fill_samples":int(market and required > base_target * fill_ratio + 1e-9),
                "raised_keep_samples":int(market and required > base_target * keep_ratio + 1e-9)}
        if day == previous_day + 1:
            observed = amounts["base_released_today"] + amounts["workshop_actual_output"]
            info.update(forecast_samples=1, forecast_signed_error=previous_forecast - observed,
                        forecast_abs_error=abs(previous_forecast - observed))
        for totals in [products[row["pid"]], cities[row["city_id"]], world]:
            totals.update(info)
    return products, cities, world


def price_gaps(folder, stop, provinces):
    gaps = defaultdict(Counter)
    for _, rows in groupby(through(folder, "product_daily", stop), key=lambda row: row["day"]):
        by_product = defaultdict(lambda: defaultdict(Counter))
        for row in rows:
            if row["trade_scope"] != "player":
                continue
            group = by_product[row["pid"]][provinces[row["city_id"]]]
            group.update(samples=1, mid=float(row["mid"]))
        for pid, regions in by_product.items():
            if len(regions) > 1:
                averages = [group["mid"] / group["samples"] for group in regions.values()]
                gaps[pid].update(gap_samples=1, gap_sum=max(averages) - min(averages))
    return gaps


def carrier_activity(folder, stop, initial_day):
    jobs = defaultdict(Counter)
    by_product = defaultdict(Counter)
    by_city = defaultdict(Counter)
    balances = {}
    world = Counter()
    baseline = json.loads((folder / "baseline.txt").read_text())
    opening_cash = {t["id"]:t["cash"] for t in baseline["traders"]}
    for row in through(folder, "npc_daily", stop):
        balances[row["npc_id"]] = row
    for row in through(folder, "commission_candidates_daily", stop):
        stage = row["stage"]
        data = {stage + "_candidate_count": int(row["count"]),
                stage + "_candidate_qty": int(row["quantity_sum"]),
                stage + "_candidate_load": int(row["capacity_sum"])}
        for group in (jobs[row["npc_id"]], by_product[row["pid"]], world):
            group.update(data)
    for row in through(folder, "npc_deliveries", stop):
        if row["phase"] == "depart":
            data = dict(commission_depart=1, commission_load=int(row["capacity_used"]),
                        commission_load_available=int(balances[row["npc_id"]]["capacity"]),
                        dispatched_qty=int(row["actual_qty"]))
            by_city[row["src"]].update(commission_out_qty=int(row["actual_qty"]))
        elif row["phase"] == "arrive":
            data = dict(commission_arrive=1, delivered_qty=int(row["delivered_qty"]))
            by_city[row["dst"]].update(commission_in_qty=int(row["delivered_qty"]))
        else:
            continue
        for group in (jobs[row["npc_id"]], by_product[row["pid"]], world):
            group.update(data)
    for row in through(folder, "npc_empty_moves", stop):
        field = "empty_" + row["phase"]
        jobs[row["npc_id"]][field] += 1
        world[field] += 1
    for row in through(folder, "finance_finite_limits", stop):
        if row["activity"] != "commission" or row["reason"] != "insufficient_funds":
            continue
        name = row["stage"] + "_funds_"
        data = {name + "rejected" if float(row["affordable"]) == 0 else name + "reduced":1}
        for group in (jobs[row["context"]], by_product[row["pid"]], by_city[row["city_id"]], world):
            group.update(data)
    for row in through(folder, "finance_npc_recirculation_daily", stop):
        if row["role"] != "logistics":
            continue
        data = {}
        if row["kind"] in ("empty", "commission") and row["status"] == "settled":
            data.update(travel_paid=float(row["paid"]), travel_waived=float(row["waived"]))
        elif row["kind"] == "commission_arrival":
            data.update(reward_paid=float(row["reward"]), quoted_loss=int(float(row["net_quote"]) < 0),
                        loaded_net_paid=float(row["net_paid"]))
        jobs[row["npc_id"]].update(data)
        world.update(data)
    for npc, row in balances.items():
        jobs[npc].update(cash_open=opening_cash[npc], cash_close=float(row["cash"]))
    world["transport_balance_paid"] = world["reward_paid"] - world["travel_paid"]
    assert int(baseline["day"]) == initial_day
    return jobs, by_product, by_city, world, balances


def workshop_activity(folder, stop):
    workshops = defaultdict(Counter)
    inputs = defaultdict(Counter)
    for row in through(folder, "industry_daily", stop):
        workshops[row["city_id"], row["industry_id"]].update(
            observations=1, max_out=float(row["desired_out"]), actual_out=float(row["actual_out"]),
            utilization_sum=float(row["utilization"]))
    for row in through(folder, "industry_inputs", stop):
        inputs[row["city_id"], row["industry_id"], row["pid"]].update(
            observations=1, required_at_full=float(row["required_at_full"]),
            consumed=float(row["consumed"]), shortage_at_full=float(row["shortage_at_full"]),
            limiting_days=int(row["limiting_input"] == "true"))
    return workshops, inputs


def analyze(folder, master):
    start = perf_counter()
    meta = json.loads((folder / "session.txt").read_text())
    assert meta["schema_version"] == 12 and meta["finance_mode"] == "finite" and meta["detail"]
    assert meta["start_day"] == 120 and meta["demand_mode"] == "B"
    assert meta["external_trade_mode"] == "external" and meta["external_trade_profile"] == "balanced_v1"
    assert meta["effective_npc_recirculation"] == meta["effective_public_spending"] == "extended"
    assert meta["private_funds_per_rank"] == 1000 and meta["logistics_demand_days"] == 5
    tables, errors = diagnose(folder, master, ("RE0004", "RE0003", "PR002"))
    verify_opening_funds(folder)
    errors.update(verify_markets_and_logistics(folder, meta))
    cities_by_province = {r["city_id"]:r["province"] for r in tables["city"]}
    result = {key:[] for key in ("comparison","city","product","industry","industry_input","npc")}
    for snapshot in tables["comparison"]:
        stop = meta["start_day"] + snapshot["days"]
        attrs = {"logistics_mode":meta["logistics_demand_mode"], "days":snapshot["days"],
                 "start_day":meta["start_day"], "horizon_days":meta["logistics_demand_days"],
                 "seed":meta["seed"]}
        products, cities, demand = detailed_demand(folder, stop, meta["logistics_target_fill_ratio"],
                                                   meta["commission_source_keep_ratio"])
        gaps = price_gaps(folder, stop, cities_by_province)
        npc, transport_products, transport_cities, transport, balances = carrier_activity(folder, stop, meta["start_day"])
        workshops, inputs = workshop_activity(folder, stop)
        exhausted = defaultdict(list)
        for row in through(folder, "finance_private_daily", stop):
            if float(row["min_intraday"]) <= 1e-9:
                exhausted[row["city_id"]].append(int(row["day"]))
        result["comparison"].append({**attrs, **snapshot, **transport,
            "load_fraction":ratio(transport["commission_load"], transport["commission_load_available"]),
            "raised_fill_samples":demand["raised_fill_samples"], "raised_keep_samples":demand["raised_keep_samples"],
            "supply_forecast_mean_abs_error":ratio(demand["forecast_abs_error"], demand["forecast_samples"]),
            "cities_at_zero_intraday":len(exhausted), "city_days_at_zero_intraday":sum(map(len, exhausted.values())),
            "region_mid_gap_avg":ratio(sum(v["gap_sum"] for v in gaps.values()),
                                       sum(v["gap_samples"] for v in gaps.values()))})
        for row in tables["city"]:
            if row["days"] != attrs["days"]:
                continue
            city = row["city_id"]
            result["city"].append({**attrs, **row, **cities[city], **transport_cities[city],
                "household_fulfillment":ratio(cities[city]["household_consumed"], cities[city]["household_today"]),
                "funds_zero_days":len(exhausted[city]), "first_funds_zero_day":next(iter(exhausted[city]), "")})
        for row in tables["product"]:
            if row["days"] != attrs["days"]:
                continue
            pid = row["pid"]
            extra = {key:amount for key, amount in products[pid].items() if key not in row}
            result["product"].append({**attrs, **row, **extra, **transport_products[pid],
                "region_mid_gap_avg":ratio(gaps[pid]["gap_sum"], gaps[pid]["gap_samples"])})
        for (city, industry), row in sorted(workshops.items()):
            result["industry"].append({**attrs, "city_id":city, "industry_id":industry, **row,
                "utilization":ratio(row["utilization_sum"], row["observations"])})
        for (city, industry, pid), row in sorted(inputs.items()):
            result["industry_input"].append({**attrs, "city_id":city, "industry_id":industry, "pid":pid,
                **row, "actual_input_fraction":ratio(row["consumed"], row["required_at_full"])})
        for npc_id, row in sorted(npc.items()):
            result["npc"].append({**attrs, "npc_id":npc_id, "role":balances[npc_id]["role"], **row,
                "transport_balance_paid":row["reward_paid"] - row["travel_paid"],
                "load_fraction":ratio(row["commission_load"], row["commission_load_available"])})
    errors["status"] = "OK"
    errors["aggregation_seconds"] = round(perf_counter() - start, 3)
    return result, errors


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("legacy", type=Path)
    parser.add_argument("demand_v1", type=Path)
    parser.add_argument("master", type=Path)
    parser.add_argument("output", type=Path)
    options = parser.parse_args()
    options.output.mkdir(parents=True, exist_ok=True)
    legacy, legacy_checks = analyze(options.legacy, options.master)
    demand, demand_checks = analyze(options.demand_v1, options.master)
    assert legacy["comparison"][0]["logistics_mode"] == "legacy"
    assert demand["comparison"][0]["logistics_mode"] == "demand_v1"
    for table in legacy:
        write_rows(options.output / (table + ".csv"), legacy[table] + demand[table])
    print(json.dumps({"legacy":legacy_checks,"demand_v1":demand_checks}, indent=2))
