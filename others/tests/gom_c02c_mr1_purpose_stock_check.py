"""Audit the MR-1 isolated observation and report market availability by city/product."""
import argparse
import csv
import hashlib
import json
import math
from collections import Counter, defaultdict
from itertools import groupby
from pathlib import Path
from time import perf_counter

from gom_c02c_d1_market_check import Definition, FIELDS, HOUSEHOLD, flat
from gom_c02c_d2a_price_check import ALPHA, price_classes, pressure

EPS = 1e-8
CREATED = ("base_output", "processing_output", "correction")
USED = tuple(field for field in FIELDS if field not in (*CREATED, "incoming"))
INDUSTRY = ("maintenance_used", "supplement_used", "processing_input")
FUNDS = ("public", "private")


def close(actual, expected, context):
    assert math.isfinite(actual) and abs(actual - expected) <= EPS, (context, actual, expected)


def records(path):
    with path.open(encoding="utf-8") as data:
        for line in data:
            yield json.loads(line)


def hash_file(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def ranks(path):
    with path.open(encoding="utf-8") as source:
        parsed = list(csv.DictReader(source))
    result = {row["product_id"]: row["priority"] for row in parsed}
    assert len(result) == len(parsed) == 82
    return result


def unpack(table, columns):
    assert len(columns) == len(set(columns))
    return {pair: dict(zip(columns, row, strict=True)) for pair, row in flat(table).items()}


def verify_opening(header, model):
    assert (header["scope"], header["observation_schema"], header["checkpoint_schema"]) == ("mr1_purpose_stock", 1, 3)
    assert (header["seed"], header["start_day"]) == (40401, 119)
    settings = header["settings"]
    assert {name: settings[name] for name in (
        "market_reconstruction_mode", "reserve", "schedule", "price_policy", "land_policy",
        "carrier_cost_policy", "order_quantity_policy", "arrival_policy", "land_seed", "start_day",
    )} == dict(market_reconstruction_mode="purpose_stock_v1", reserve="standard", schedule="phased_v1",
               price_policy="local_v1", land_policy="off", carrier_cost_policy="paid_v1",
               order_quantity_policy="floor_v1", arrival_policy="policy_default", land_seed=40401, start_day=119)
    expected, prices = model.market("standard")
    initial = flat(header["stock"])
    purposes = flat(header["purpose"])
    assert initial.keys() == purposes.keys() == expected.keys()
    assert flat(header["price"]) == prices
    assert header["province"] == {city: data["province"] for city, data in model.household.cities.items()}
    assert header["funds"]["treasury"] == {} and header["funds"]["player"] == 500
    for kind, coefficient in zip(FUNDS, (100, 1000), strict=True):
        assert header["funds"][kind] == {
            city: coefficient * int(data["legacy_rank"]) for city, data in model.household.cities.items()
        }
    for pair in initial:
        for key, value in expected[pair].items():
            close(initial[pair][key], value, (pair, key))
        ledger = purposes[pair]
        close(ledger["free"], initial[pair]["qty"], pair)
        assert not ledger["assigned"] and not ledger["last_used"] and not ledger["handoff"]
        assert 0 <= ledger["protected"] <= ledger["free"]
    return {pair: row["qty"] for pair, row in initial.items()}, prices


def verify_protection(row, detail, context):
    if not detail:
        close(row["protected"], 0, context)
        return
    assert len(detail["net_by_stage"]) == len(detail["prefix"]) == 5
    close(math.fsum(detail["net_by_stage"]), detail["without_supply"], context)
    close(detail["demand"] - detail["assigned"], detail["without_supply"], context)
    prefix = cumulative = 0.0
    for stage, (need, value) in enumerate(zip(detail["net_by_stage"], detail["prefix"], strict=True)):
        assert need >= 0 and detail["base_floor"] >= 0
        cumulative += need
        if stage == 2:
            cumulative -= detail["base_floor"]
        prefix = max(prefix, cumulative)
        close(value, prefix, context)
    close(detail["required"], prefix, context)
    close(row["protected"], min(row["free"], prefix), context)
    close(math.fsum(detail["by_purpose"].values()), row["protected"], context)
    close(detail["unprotected"], max(0, prefix - row["protected"]), context)


def verify_activity(parts, flows, desired, repayment, priority, context):
    totals = Counter()
    kinds = dict(household="H", business="I", public="P")
    for purpose, row in parts.items():
        kind = kinds.get(purpose, "I" if purpose.startswith("industry:") else "?")
        assert kind in priority and all(math.isfinite(q) and q >= 0 for q in row.values())
        assert row["assigned_used"] == 0  # representative run begins all-free and has no procurement
        close(row["released"], max(0, row["temporary"] - row["temporary_used"]), context)
        close(row["unmet"], max(0, row["requested"] - row["free_used"]), context)
        totals[purpose if purpose in kinds else "industry"] += row["free_used"]
    for purpose, fields in (("household", HOUSEHOLD), ("industry", INDUSTRY),
                            ("public", ("public_used",)), ("business", ("business_used",))):
        close(totals[purpose], math.fsum(flows[key] for key in fields), (context, purpose))
    close(parts.get("household", {}).get("requested", 0), desired + repayment, context)


def track(stats, row, balance, activity, protection):
    stats["positive_days"] += int(balance["purchase_limit"] >= 1)
    stats["stock_days"] += int(row["closing"] > EPS)
    stats["stock_without_lot_days"] += int(row["closing"] > EPS and balance["purchase_limit"] == 0)
    stats["empty_days"] += int(row["closing"] <= EPS)
    stats["protection_to_zero_days"] += int(balance["all_stock_limit"] >= 1 and balance["purchase_limit"] == 0)
    stats["stock_sum"] += row["closing"]
    stats["free_sum"] += balance["free"]
    stats["assigned_sum"] += math.fsum(balance["assigned"].values())
    stats["protected_sum"] += balance["protected"]
    stats["sale_sum"] += balance["sale_quantity"]
    stats["sale_limit_sum"] += balance["purchase_limit"]
    stats["all_stock_limit_sum"] += balance["all_stock_limit"]
    stats["max_sale"] = max(stats["max_sale"], balance["sale_quantity"])
    stats["unprotected_sum"] += protection.get("unprotected", 0)
    stats["base_output_days"] += int(row["base_output"] > EPS)
    stats["processing_output_days"] += int(row["processing_output"] > EPS)
    stats["base_output_sum"] += row["base_output"]
    stats["processing_output_sum"] += row["processing_output"]
    for purpose, detail in activity.items():
        kind = "industry" if purpose.startswith("industry:") else purpose
        stats[kind + "_unmet_sum"] += detail["unmet"]
        stats[kind + "_unallocated_sum"] += detail["unallocated"]
    for kind, active in (("positive", balance["purchase_limit"] >= 1), ("zero", balance["purchase_limit"] == 0)):
        running = "run_" + kind
        longest = "max_consecutive_" + kind
        stats[running] = stats[running] + 1 if active else 0
        stats[longest] = max(stats[running], stats[longest])


def write_csv(path, rows):
    keys = list(dict.fromkeys(key for row in rows for key in row))
    with path.open("w", encoding="utf-8", newline="") as target:
        writer = csv.DictWriter(target, keys, lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)


def without_supply(balance, protection):
    free = max(0, balance["free"] - balance["handoff"])
    demand = protection["without_supply"] if protection else 0
    protected = min(free, demand)
    sale = free - protected
    current = balance["purchase_limit"]
    assert protected + EPS >= balance["protected"]
    # Prefer the recorded floor when the protection is unchanged at log precision.
    if math.isclose(protected, balance["protected"], rel_tol=0, abs_tol=1e-11):
        return protected, balance["sale_quantity"], current, current, current
    limit = min(current, math.floor(sale))
    nearest = round(sale)
    if nearest > 0 and math.isclose(sale, nearest, rel_tol=0, abs_tol=1e-10):
        return protected, sale, limit, min(current, nearest - 1), min(current, nearest)
    return protected, sale, limit, limit, limit


def audit(path, destination, compare_without_supply=False):
    started = perf_counter()
    data = records(path)
    header = next(data)
    assert header["detail"] and header["days"] in (8, 120)
    model = Definition()
    previous, mids = verify_opening(header, model)
    classes = price_classes(model)
    mapping_path = Path("data/economy_v1/mr/purpose_priority.csv")
    order = ranks(mapping_path)
    csv_hash = hash_file(mapping_path)
    assert header["priority"] == hashlib.sha256(f"purpose_priority_20261210_prefix_v1:{csv_hash}".encode()).hexdigest()
    ema = {pair: pressure(previous[pair], model.nominal[pair]["target"], .25)[0] for pair in previous}
    summaries = defaultdict(Counter)
    daily_groups = defaultdict(list)
    supply_floors = {}
    caps_removed = Counter()
    withheld_capacity = Counter()
    free_capacity = Counter()
    presence = defaultdict(list)
    diagnostics = Counter()
    priority_diagnostics = Counter()
    max_balance = 0.0
    max_world = 0.0
    max_rounding = 0
    no_supply = defaultdict(Counter)
    no_supply_daily = defaultdict(list)
    no_supply_products = defaultdict(set)
    for date in range(120, 120 + header["days"]):
        frame = next(data)
        assert frame["day"] == date and frame["funds"] == header["funds"]
        columns = header["columns"]
        flows = unpack(frame["flows"], columns["flows"])
        balances = unpack(frame["purpose"]["balances"], columns["balances"])
        activity = flat(frame["purpose"]["activity"])
        protection = flat(frame["purpose"]["protection"])
        substitutions = Counter()
        for event in frame["substitutions"]:
            assert event["quantity"] >= 0 and event["source"] != event["target"]
            substitutions[event["city_id"], event["target"]] += event["quantity"]
        for blocked in frame["purpose"]["substitution_limits"]:
            pair = blocked["city"], blocked["target"]
            diagnostics[pair] += 1
            priority_diagnostics[pair] += blocked["household_precedes_industry"]
        price = unpack(frame["price"], columns["price"])
        normal = flat(frame["household_desired"])
        repayment = flat(frame["household_repayment"])
        assert flows.keys() == balances.keys() == price.keys() == previous.keys()
        assert set(activity) <= flows.keys() and set(protection) <= flows.keys()
        stock_next = {}
        available_products = Counter()
        capacity_per_group = Counter()
        products_in_scope = defaultdict(set)
        no_supply_today = defaultdict(set)
        world_residual = defaultdict(list)
        for pair, row in flows.items():
            city, pid = pair
            context = date, city, pid
            b = balances[pair]
            assert not b["assigned"] and not b["last_used"] and b["handoff"] == 0
            quantities = (*row.values(), b["free"], b["protected"], b["sale_quantity"])
            assert all(q >= 0 and math.isfinite(q) for q in quantities), context
            assert row["incoming"] == 0 and row["correction"] <= 1e-9
            # Same-stage processing outputs cannot feed any recipe on that day.
            assert row["processing_input"] <= math.fsum([
                row["opening"], row["base_output"], -row["maintenance_used"], -row["supplement_used"]
            ]) + EPS, context
            close(row["opening"], previous[pair], context)
            close(row["closing"], b["free"] + math.fsum(b["assigned"].values()), context)
            delta = math.fsum([row["closing"], -row["opening"], *(-row[k] for k in CREATED), *(row[k] for k in USED)])
            close(delta, 0, context)
            max_balance = max(max_balance, abs(delta))
            world_residual[pid].append(delta)
            close(b["sale_quantity"], b["free"] - b["protected"], context)
            assert b["all_protected_limit"] == 0 and b["purchase_limit"] <= b["all_stock_limit"]
            for integer, amount in ((b["purchase_limit"], b["sale_quantity"]), (b["all_stock_limit"], row["closing"])):
                if integer != math.floor(amount):
                    assert 0 <= amount - (integer + 1) <= EPS, context
                    max_rounding += 1
            part = activity.get(pair, {})
            p = protection.get(pair, {})
            verify_protection(b, p, context)
            verify_activity(part, row, normal.get(pair, 0), repayment.get(pair, 0), order[pid], context)
            close(substitutions[pair], row["current_substitute_used"] + row["deferred_substitute_used"], context)
            assert row["base_output"] + EPS >= supply_floors.get(pair, 0), context
            stock_next[pair] = row["closing"]
            shortage, ratio = pressure(row["closing"], model.nominal[pair]["target"], .25)
            capital_base = float(model.products[pid]["base_price"])
            wanted = capital_base * ratio
            predicted = mids[pair] + ALPHA[classes[pid]] * (wanted - mids[pair])
            close(price[pair]["mid"], predicted, context)
            ema[pair] += .30 * (shortage - ema[pair])
            width = max(.04, min(.30, .10 + .10 * ema[pair]))
            for key, value in (("ema", ema[pair]), ("spread", width),
                               ("bid", max(1.0, predicted * (1 - width / 2))),
                               ("ask", max(1.0, predicted * (1 + width / 2)))):
                close(price[pair][key], value, (context, key))
            mids[pair] = price[pair]["mid"]
            track(summaries[pair], row, b, part, p)
            available_products[city] += int(b["purchase_limit"] > 0)
            if compare_without_supply:
                protected, sale, limit, lower, upper = without_supply(b, p)
            for scope in ("world", "Pilton") if header["province"][city] == "Pilton" else ("world",):
                if b["purchase_limit"]:
                    products_in_scope[scope].add(pid)
                size = header["products"][pid]["size"]
                capacity_per_group[scope] += b["purchase_limit"] * size
                caps_removed[scope] += (b["all_stock_limit"] - b["purchase_limit"]) * size
                withheld_capacity[scope] += b["protected"] * size
                free_capacity[scope] += b["free"] * size
                if compare_without_supply:
                    metric = no_supply[scope]
                    if limit:
                        no_supply_today[scope].add(pid)
                    metric["capacity"] += limit * size
                    metric["capacity_lower"] += lower * size
                    metric["capacity_upper"] += upper * size
                    metric["fractional_capacity"] += sale * size
                    metric["protected_capacity"] += protected * size
                    metric["protection_to_zero_days"] += int(b["all_stock_limit"] >= 1 and limit == 0)
                    metric["extra_zero_days"] += int(b["purchase_limit"] >= 1 and limit == 0)
                    metric["boundary_rows"] += int(lower != upper)
                    assert bool(lower) == bool(limit) == bool(upper), ("ambiguous first unit", context)
        for pid, parts in world_residual.items():
            residual = math.fsum(parts)
            close(residual, 0, (date, pid))
            max_world = max(max_world, abs(residual))
        for key in ("world", "Pilton"):
            daily_groups[key].append((len(products_in_scope[key]), capacity_per_group[key]))
            if compare_without_supply:
                assert no_supply_today[key] <= products_in_scope[key]
                no_supply_daily[key].append(len(no_supply_today[key]))
                no_supply_products[key].update(no_supply_today[key])
            for item in order:
                presence[key, item].append(item in products_in_scope[key])
        for city in header["province"]:
            daily_groups[city].append(available_products[city])
        previous = stock_next
        supply_floors = {pair: p["base_floor"] for pair, p in protection.items()}
    footer = next(data)
    assert footer["complete"] and footer["day"] == 119 + header["days"] and next(data, None) is None
    assert footer["funds"] == header["funds"] and footer["rng"] == 197902706
    print(json.dumps(dict(source=header["source"], days=header["days"], sha256=hash_file(path),
                          bytes=path.stat().st_size, elapsed_seconds=footer["elapsed_usec"] / 1e6,
                          checker_seconds=perf_counter() - started, markets=len(summaries), rounding_edges=max_rounding,
                          master=header["master"], geography=header["geography"], priority=header["priority"],
                          price_policy=header["price_policy"], next_rng=footer["rng"], end_digest=footer["final_digest"],
                          funds=500 + sum(sum(header["funds"][kind].values()) for kind in FUNDS),
                          max_market_residual=max_balance, max_world_residual=max_world), ensure_ascii=False))
    if compare_without_supply:
        result = {}
        for scope in ("world", "Pilton"):
            days = header["days"]
            metric = no_supply[scope]
            products = no_supply_daily[scope]
            result[scope] = {
                "sale_products_min": min(products), "sale_products_max": max(products),
                "sale_products_mean": sum(products) / days,
                "ever_sale_products": len(no_supply_products[scope]),
                "integer_capacity_mean": metric["capacity"] / days,
                "integer_capacity_mean_bounds": [metric["capacity_lower"] / days, metric["capacity_upper"] / days],
                "fractional_capacity_mean": metric["fractional_capacity"] / days,
                "protected_capacity_mean": metric["protected_capacity"] / days,
                "protection_to_zero_market_days": metric["protection_to_zero_days"],
                "extra_zero_market_days": metric["extra_zero_days"],
                "integer_boundary_rows": metric["boundary_rows"],
            }
        print(json.dumps({"without_supply": result}, ensure_ascii=False))
    if destination:
        destination.mkdir(parents=True, exist_ok=True)
        output(header, summaries, daily_groups, caps_removed, withheld_capacity, free_capacity, presence,
               diagnostics, priority_diagnostics, destination)


def output(header, stats, daily, removed, withheld, free, presence, diagnostics, priority_diagnostics, destination):
    count = header["days"]
    def ratio(num, den):
        return num / den if den else ""
    pairs = []
    groups = defaultdict(Counter)
    producer_groups = defaultdict(Counter)
    for (city, pid), values in sorted(stats.items()):
        public = {k: v for k, v in values.items() if not k.startswith("run_")}
        province = header["province"][city]
        pairs.append(dict(city=city, province=province, product=pid, **public,
                          stock_without_lot_ratio=ratio(values["stock_without_lot_days"], values["stock_days"]),
                          earlier_substitution_candidates=diagnostics[city, pid],
                          higher_priority_substitution_candidates=priority_diagnostics[city, pid]))
        for scope in ("world", "Pilton") if province == "Pilton" else ("world",):
            groups[scope, pid].update(public)
            groups[scope, pid]["registered_markets"] += 1
            groups[scope, pid]["ever_sale_markets"] += bool(values["positive_days"])
            producer_groups[scope]["earlier_substitution_candidates"] += diagnostics[city, pid]
            producer_groups[scope]["higher_priority_substitution_candidates"] += priority_diagnostics[city, pid]
            if values["base_output_sum"] + values["processing_output_sum"] > EPS:
                producer_groups[scope]["producers"] += 1
                if values["positive_days"] == 0:
                    producer_groups[scope]["producers_never_sale"] += 1
                    producer_groups[scope]["producers_never_sale_even_without_protection"] += not values["all_stock_limit_sum"]
    write_csv(destination / "city_product.csv", pairs)
    fields = ["positive_days", "stock_days", "stock_without_lot_days", "empty_days", "protection_to_zero_days", "stock_sum",
              "free_sum", "assigned_sum", "protected_sum", "sale_sum", "sale_limit_sum", "all_stock_limit_sum",
              "unprotected_sum", "base_output_days", "processing_output_days", "base_output_sum", "processing_output_sum",
              "industry_unmet_sum", "business_unmet_sum", "public_unmet_sum", "household_unmet_sum",
              "industry_unallocated_sum", "business_unallocated_sum", "public_unallocated_sum", "household_unallocated_sum"]
    write_csv(destination / "product.csv", [
        dict(scope=scope, product=pid, registered_markets=v["registered_markets"], ever_sale_markets=v["ever_sale_markets"],
             **{key: v[key] for key in fields}, days_with_lot=sum(presence[scope, pid]),
             max_consecutive_zero_days=max((sum(1 for _ in group) for value, group in groupby(presence[scope, pid])
                                            if not value), default=0),
             free_ratio=ratio(v["free_sum"], v["stock_sum"]),
             assigned_ratio=ratio(v["assigned_sum"], v["stock_sum"]),
             protection_share_of_free=ratio(v["protected_sum"], v["free_sum"]),
             stock_without_lot_ratio=ratio(v["stock_without_lot_days"], v["stock_days"]))
        for (scope, pid), v in sorted(groups.items())
    ])
    write_csv(destination / "city.csv", [
        dict(city=city, province=header["province"][city], min_sale_products=min(daily[city]),
             max_sale_products=max(daily[city]), mean_sale_products=sum(daily[city]) / count,
             no_merchant_stock_days=daily[city].count(0))
        for city in sorted(header["province"])
    ])
    region = {}
    for scope in ("world", "Pilton"):
        rows = [v for (group, _), v in groups.items() if group == scope]
        metrics = Counter()
        for row in rows:
            metrics.update(row)
        products, capacities = zip(*daily[scope], strict=True)
        region[scope] = dict(
            markets=metrics["registered_markets"], product_types=len(rows),
            ever_sale_product_types=sum(bool(row["ever_sale_markets"]) for row in rows),
            stock_market_days=metrics["stock_days"], zero_stock_market_days=metrics["empty_days"],
            stock_without_lot_market_days=metrics["stock_without_lot_days"],
            protection_to_zero_market_days=metrics["protection_to_zero_days"],
            stock_without_lot_ratio=ratio(metrics["stock_without_lot_days"], metrics["stock_days"]),
            min_sale_products=min(products), max_sale_products=max(products), mean_sale_products=sum(products) / count,
            mean_sale_capacity=sum(capacities) / count, mean_capacity_removed=removed[scope] / count,
            mean_protected_capacity=withheld[scope] / count,
            mean_free_capacity=free[scope] / count,
            protection_share_of_free_capacity=ratio(withheld[scope], free[scope]),
            **producer_groups[scope],
        )
    (destination / "regions.json").write_text(json.dumps(region, indent=2) + "\n", encoding="utf-8")


def compare(first, second):
    a, b = records(first), records(second)
    headers = next(a), next(b)
    assert headers[0]["detail"] and not headers[1]["detail"] and headers[0]["days"] == headers[1]["days"] == 8
    assert {k: v for k, v in headers[0].items() if k != "detail"} == {k: v for k, v in headers[1].items() if k != "detail"}
    for date in range(120, 128):
        x, y = next(a), next(b)
        assert y.keys() == {"day", "digest", "funds"}
        assert x["day"] == y["day"] == date and x["digest"] == y["digest"] and x["funds"] == y["funds"]
    end = next(a), next(b)
    assert {k: v for k, v in end[0].items() if k != "elapsed_usec"} == {k: v for k, v in end[1].items() if k != "elapsed_usec"}
    assert next(a, None) is None and next(b, None) is None
    print("8 days: detail full/off state, funds, final digest and next RNG identical")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--compare-off", type=Path)
    parser.add_argument("--without-supply", action="store_true", help="compare a reserve with no future local output credit")
    options = parser.parse_args()
    audit(options.trace, options.output, options.without_supply)
    if options.compare_off:
        compare(options.trace, options.compare_off)
