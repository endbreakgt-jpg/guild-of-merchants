"""Verify the isolated MR-3 trace and calculate independent single-product trip candidates."""
import argparse
import csv
import json
import math
from collections import Counter, defaultdict
from pathlib import Path
from time import perf_counter

from gom_c02c_mr1_purpose_stock_check import Definition, close, hash_file, records, unpack
from gom_c02c_mr2_purpose_orders_check import verify_lifecycle, window
from gom_c02c_mr3_nominal_check import DATA, allocate, routes, table, wholesale

EPS = 1e-8
CAPACITY = 40
CASH = 500
COSTS = {"travel_per_day": 2.0, "tax_per_capacity": .05, "pay_toll": True,
    "sale_tax": .03, "rank_tax_k": .02, "rank_multipliers": [0, .85, .9, .95, 1, 1.05, 1.1, 1.15, 1.2, 1.25, 1.3]}
CREATED = ("incoming", "base_output", "processing_output", "correction")
CONSUMED = ("processing_input", "maintenance_used", "supplement_used", "current_normal_used",
    "current_substitute_used", "deferred_normal_used", "deferred_substitute_used", "business_used", "public_used")
DESIRED = ("current_normal_used", "current_substitute_used", "deferred_normal_used", "deferred_substitute_used")


def market_geography():
    ranks, province = {}, {}
    for row in table(DATA / "cities.csv"):
        ranks[row["city_id"]] = int(row["CityRANK"])
        province[row["city_id"]] = row["province"]
    roads = [{**row, "days": int(row["days"]), "toll": float(row["toll"])} for row in table(DATA / "routes.csv")]
    return ranks, province, roads


def validate_structure(header, definition, ranks, roads):
    entries = header["structure"]
    assert set(entries) == set(ranks) and all(set(row) == set(definition.products) for row in entries.values())
    net = {}
    for city, fields in entries.items():
        for pid, row in fields.items():
            nominal = header["nominal"][city][pid]
            expected = definition.nominal[city, pid]
            for key in ("s", "h", "i", "b", "p"):
                close(nominal[key], expected[key], (city, pid, key))
            demand = sum(nominal[key] for key in ("h", "i", "b", "p"))
            close(row["supply"], nominal["s"], (city, pid, "s"))
            close(row["demand"], demand, (city, pid, "d"))
            net[city, pid] = nominal["s"] - demand
    paths = routes(roads, ranks, COSTS)
    refs, deliveries, remaining, _ = allocate(net, definition.products, paths, ranks, COSTS)
    left = Counter()
    statuses = Counter()
    for (city, pid), quantity in net.items():
        row = entries[city][pid]
        base = float(definition.products[pid]["base_price"])
        size = int(definition.products[pid]["carry_size"])
        active = row["supply"] > 0 or row["demand"] > 0
        expected = refs[city, pid] if active else None
        close(row["base"], base, (city, pid))
        if expected is None:
            assert row["regional"] is None and row["reference_fallback"], (city, pid)
        else:
            close(row["regional"], expected, (city, pid))
            assert not row["reference_fallback"], (city, pid)
        close(row["reference"], expected if expected is not None else base, (city, pid))
        close(row["net_supply"], max(0, quantity), (city, pid))
        close(row["net_need"], max(0, -quantity), (city, pid))
        close(row["remaining_need"], remaining[city, pid], (city, pid))
        close(row["allocated"], sum(q for _, q, _, _ in deliveries[city, pid]), (city, pid))
        if quantity < -1e-10:
            close(row["coverage"], row["allocated"] / -quantity, (city, pid))
        else:
            assert row["coverage"] is None
        for actual, (source, q, price, days) in zip(row["sources"], deliveries[city, pid], strict=True):
            assert (actual["origin"], actual["days"], tuple(actual["cities"])) == (source, days, paths[source, city][1])
            close(actual["quantity"], q, (city, pid, source))
            close(actual["price"], price, (city, pid, source))
            freight, _ = wholesale(base, size, ranks[city], COSTS, paths[source, city])
            close(actual["freight"], freight, (city, pid, source))
            close(sum(actual[k] for k in ("travel", "tax", "toll")), freight, (city, pid, source))
            close(actual["price"] * (1 - actual["sale_tax_rate"]), base + freight + actual["service"], (city, pid))
            assert actual["freshness_review"] == (definition.products[pid]["decay_review"] == "H" and days > 2)
            left[source, pid] += q
        statuses[row["reason"]] += 1
    for pair, quantity in net.items():
        city, pid = pair
        close(entries[city][pid]["remaining_supply"], max(0, quantity) - left[pair], pair)
    for city, rows in header["price"].items():
        assert rows.keys() == header["stock"][city].keys()
        for pid, ref in rows.items():
            close(ref, entries[city][pid]["reference"], (city, pid))
    return statuses


def decode_book(packed, columns):
    return {**packed, "open": {key: dict(zip(columns, row, strict=True)) for key, row in packed["open"].items()}}


def validate_balance(day, rows, balances, previous):
    assert rows.keys() == balances.keys() == previous.keys()
    peak = 0.0
    for pair, flow in rows.items():
        balance = balances[pair]
        assert all(math.isfinite(q) and q >= 0 for q in flow.values()), (day, pair, flow)
        close(flow["opening"], previous[pair], (day, pair, "opening"))
        assert flow["incoming"] == 0.0 and flow["correction"] <= 1e-9 + EPS
        residual = abs(flow["opening"] + math.fsum(flow[k] for k in CREATED) -
            math.fsum(flow[k] for k in CONSUMED) - flow["closing"])
        assert residual < 1e-6, (day, pair, residual)
        peak = max(peak, residual)
        assert not balance["assigned"] and balance["handoff"] == 0, (day, pair, balance)
        close(balance["free"], flow["closing"], (day, pair, "free"))
        assert 0.0 <= balance["protected"] <= balance["free"] + EPS
        close(balance["sale_quantity"], balance["free"] - balance["protected"], (day, pair, "sale"))
        assert balance["purchase_limit"] <= balance["sale_quantity"] + EPS
        assert balance["purchase_limit"] + 1 >= balance["sale_quantity"] - EPS
    return peak


def verify_margins(header, definition):
    values = {}
    for key, row in header["margins"].items():
        placement, city, product, _, nominal, recipe_inputs = definition.production.recipes[key]
        assert (row["placement"], row["city"], row["product"]) == (placement, city, product)
        close(nominal, row["nominal_output"], key)
        assert row["inputs"].keys() == recipe_inputs.keys(), key
        stock = header["structure"][city]
        output = row["nominal_output"] * stock[row["product"]]["reference"]
        material = 0.0
        for pid, item in row["inputs"].items():
            close(item["quantity"], nominal * recipe_inputs[pid], (key, pid))
            close(item["reference"], stock[pid]["reference"], (key, pid))
            close(item["regional_unfilled"], stock[pid]["remaining_need"], (key, pid))
            assert item["reference_fallback"] == stock[pid]["reference_fallback"]
            material += item["quantity"] * item["reference"]
        close(material, row["material_value"], key)
        close(output, row["product_value"], key)
        close(material / output, row["material_ratio"], key)
        close(output - material, row["material_margin"], key)
        values[key] = row["material_ratio"]
    return values


class Trips:
    def __init__(self, ranks, province, roads):
        self.ranks = ranks
        self.province = province
        self.roads = roads
        self.paths = {}
        self.summary = defaultdict(Counter)
        self.examples = {}
        self.products = defaultdict(Counter)

    def path(self, capacity_used, origin, dest):
        if capacity_used not in self.paths:
            self.paths[capacity_used] = routes(self.roads, self.ranks, COSTS, capacity_used, service=0)
        return self.paths[capacity_used].get((origin, dest))

    def day(self, day, desired, offered):
        co_load = defaultdict(set)
        for pid, buys in desired.items():
            sellers = offered.get(pid, [])
            for dest, key, bid, affordable, size in buys:
                if not any(s[0] != dest for s in sellers):
                    self.summary["all"]["buy_without_other_city_sell"] += 1
                for origin, ask, surplus in sellers:
                    if origin == dest:
                        self.summary["all"]["same_city_pair"] += 1
                        self.summary["all"]["same_city_bid_at_least_ask"] += bid >= ask
                        continue
                    inside = (self.province[origin] == "Pilton", self.province[dest] == "Pilton")
                    scope = "Pilton_internal" if all(inside) else "Pilton_cross" if any(inside) else "other"
                    counts = self.summary[scope]
                    counts["pairs"] += 1
                    self.products[pid]["pairs"] += 1
                    if not self.path(0, origin, dest):
                        counts["no_route"] += 1
                        continue
                    if size > CAPACITY:
                        counts["over_capacity"] += 1
                        continue
                    if not affordable:
                        counts["buyer_budget"] += 1
                        continue
                    cap = min(affordable, surplus, CAPACITY // size)
                    for qty in range(cap, 0, -1):
                        days, _, travel, tax, toll, _ = self.path(size * qty, origin, dest)
                        freight = travel + tax + toll
                        if ask * qty + freight <= CASH + EPS:
                            break
                    else:
                        counts["merchant_budget"] += 1
                        continue
                    empty = sum(self.path(0, dest, origin)[2:5])
                    tax_rate = COSTS["sale_tax"] * (1 + COSTS["rank_tax_k"] * (self.ranks[dest] - 5))
                    purchase = ask * qty
                    gross_sales = bid * qty
                    sale_tax = gross_sales * tax_rate
                    gross = gross_sales - purchase
                    net = gross - sale_tax - freight
                    round_trip = net - empty
                    counts["costed"] += 1
                    if gross <= EPS:
                        counts["no_positive_spread"] += 1
                    elif net <= EPS:
                        counts["spread_lost_to_costs"] += 1
                    if net > EPS:
                        co_load[scope, origin, dest].add(pid)
                    counts["positive_one_way"] += net > EPS
                    counts["positive_round_trip"] += round_trip > EPS
                    counts["fresh_risk"] += self.products[pid]["fresh"] > 0 and days > 2
                    self.products[pid]["positive_one_way"] += net > EPS
                    self.products[pid]["positive_round_trip"] += round_trip > EPS
                    sample = {"day": day, "product": pid, "origin": origin, "destination": dest, "order": key,
                        "days": days, "qty": qty, "ask": ask, "bid": bid, "purchase": purchase, "gross_sales": gross_sales,
                        "sale_tax": sale_tax, "travel": travel, "toll": toll, "travel_tax": tax, "freight": freight,
                        "gross": gross, "one_way": net, "empty_return": empty, "round_trip": round_trip}
                    for name in (scope, pid):
                        if name not in self.examples or sample["round_trip"] > self.examples[name]["round_trip"]:
                            self.examples[name] = sample
        for (scope, _, _), products in co_load.items():
            self.summary[scope]["same_route_multi_product_day"] += len(products) > 1


def audit(path, output):
    started = perf_counter()
    data = records(path)
    header = next(data)
    assert (header["scope"], header["checkpoint_schema"], header["observation_schema"]) == ("mr3_regional_price", 5, 1)
    assert header["detail"] and header["days"] in (8, 120) and header["start_day"] == 119 and header["seed"] == 40401
    assert header["settings"]["market_reconstruction_mode"] == header["price_parameters"]["policy"] == "regional_price_v1"
    assert sum(header["funds"]["public"].values()) + sum(header["funds"]["private"].values()) + header["funds"]["player"] == 92900
    definition = Definition()
    ranks, province, roads = market_geography()
    structure = validate_structure(header, definition, ranks, roads)
    margins = verify_margins(header, definition)
    times = Trips(ranks, province, roads)
    sizes = {pid: int(row["carry_size"]) for pid, row in definition.products.items()}
    for pid, row in definition.products.items():
        times.products[pid]["fresh"] = int(row["decay_review"] == "H")
    prices = {(city, pid): row["reference"] for city, items in header["structure"].items() for pid, row in items.items()}
    desired = definition.household.quantities(definition.household.price_plans(prices))
    base_desired = definition.household.quantities(definition.household.price_plans({}))
    previous = {(c, p): r["qty"] for c, rows in header["stock"].items() for p, r in rows.items()}
    expected_open, _ = definition.market("standard")
    assert expected_open.keys() == previous.keys()
    for pair, qty in previous.items():
        close(qty, expected_open[pair]["qty"], pair)
    cols = header["columns"]
    previous_book = decode_book(header["opening_book"], cols["order"])
    verify_lifecycle(None, previous_book, [], True)
    aggregates = defaultdict(Counter)
    region = defaultdict(Counter)
    peak = 0.0
    for day in range(120, 120 + header["days"]):
        frame = next(data)
        assert frame["day"] == day and frame["funds"] == header["funds"]
        assert frame["structure"] == header["price_parameters"]["structure"]
        flows = unpack(frame["flows"], cols["flows"])
        balances = unpack(frame["balances"], cols["balances"])
        peak = max(peak, validate_balance(day, flows, balances, previous))
        assert frame["max_residual"] <= 1e-6
        previous = {pair: row["closing"] for pair, row in flows.items()}
        estimated = {(c, p): q for c, items in frame["household_desired"].items() for p, q in items.items()}
        for pair in desired.keys() | estimated.keys():
            close(estimated.get(pair, 0), desired.get(pair, 0), (day, pair, "C price projection"))
        for city, pid in sorted(estimated.keys() | base_desired.keys()):
            if pid not in sizes:
                continue
            x = estimated.get((city, pid), 0) * sizes[pid]
            y = base_desired.get((city, pid), 0) * sizes[pid]
            for group in ("world", "Pilton") if province[city] == "Pilton" else ("world",):
                region[group]["household_desired_capacity"] += x
                region[group]["household_base_capacity"] += y
        for (city, pid), flow in flows.items():
            pair = city, pid
            row = aggregates[pair]
            row["desired"] += estimated.get(pair, 0)
            row["desired_base"] += base_desired.get(pair, 0)
            row["consumed"] += sum(flow[k] for k in DESIRED)
            row["production"] += flow["processing_output"]
            row["free_sale_days"] += balances[pair]["purchase_limit"] > 0
            row["free_sale_qty"] += balances[pair]["purchase_limit"]
            for group in ("world", "Pilton") if province[city] == "Pilton" else ("world",):
                region[group]["household_consumed_capacity"] += sum(flow[k] for k in DESIRED) * sizes[pid]
                region[group]["processing_output_capacity"] += flow["processing_output"] * sizes[pid]
        assert not any(v < 0 for d in frame["household_repayment"].values() for v in d.values())
        book = decode_book(frame["book"], cols["order"])
        verify_lifecycle(previous_book, book, [dict(zip(cols["events"], e, strict=True)) for e in frame["events"]])
        previous_book = book
        assert frame["offers"].keys() == book["open"].keys()
        budgets = defaultdict(Counter)
        buyers, sellers = defaultdict(list), defaultdict(list)
        for key, raw in frame["offers"].items():
            city, purpose, pid, side = key.split("/")
            pair = city, pid
            context = day, key
            order = book["open"][key]
            product = definition.products[pid]
            sale_qty = balances.get(pair, {}).get("purchase_limit", 0)
            quote = dict(zip(cols["offer"], raw[:len(cols["offer"])], strict=True))
            remaining = raw[len(cols["offer"]):]
            quantity, price, mid = quote["quantity"], quote["price"], prices[pair]
            assert quote["order_id"] == order["id"] and quantity == order["open_qty"] > 0
            assert order["updated"] == day and order["reserved"] == order["delivered"] == 0
            assert quote["reference_fallback"] == header["structure"][city][pid]["reference_fallback"]
            close(quote["reference"], mid, context)
            close(order["price"], mid, context)
            groups = ("world", "Pilton") if province[city] == "Pilton" else ("world",)
            aggregates[pair][side + "_opens"] += 1
            aggregates[pair][side + "_qty"] += quantity
            aggregates[pair][side + "_price_x_qty"] += quantity * price
            for group in groups:
                region[group][side + "_opens"] += 1
                region[group][side + "_capacity_qty"] += quantity * sizes[pid]
            if side == "sell":
                assert not remaining and purpose == "free" and quantity == sale_qty
                close(order["raw"], balances[pair]["sale_quantity"], context)
                output_rate = header["nominal"][city][pid]["s"]
                cut = .15 * min(1, max(0, order["raw"] / (output_rate * window(product)) - 1)) if output_rate else 0.0
                close(quote["discount"], cut, context)
                close(price, mid * (1 - cut), context)
                sellers[pid].append((city, price, quantity))
                continue
            assert side == "buy" and len(remaining) == 6
            if remaining[0]:
                assert quantity == 1 and 0 < order["raw"] < 1 and product["decay_review"] != "H", context
            else:
                assert quantity <= order["raw"] + EPS and quantity + 1 >= order["raw"] - EPS, context
            requested, deficit = quote["lead_requested"], quote["lead_deficit"]
            assert 0 <= deficit <= requested + EPS, context
            pressure = min(1, deficit / requested) if requested else 0
            close(pressure, quote["urgency"], context)
            close(price, mid * (1 + .10 * pressure), context)
            account = ["city_public", city, "funds"] if purpose == "public" else ["city_private", city, ""]
            assert account == order["payer"], context
            available = header["funds"]["public" if purpose == "public" else "private"][city]
            budgets["/".join(account)]["available"] = available
            budgets["/".join(account)]["wanted"] += quantity * price
            affordable = min(quantity, math.floor((available + 1e-10) / price))
            assert remaining[-1] == affordable, (context, remaining[-1], affordable)
            buyers[pid].append((city, key, price, affordable, sizes[pid]))
            for group in groups:
                region[group]["small"] += bool(remaining[0])
                region[group]["real_source_missing"] += remaining[1] != "actual"
                region[group]["unregistered_buy"] += pair not in balances
                region[group]["full_urgency"] += pressure >= 1 - EPS
        assert set(frame["budget"]) == set(budgets)
        for account, budget in budgets.items():
            reported = frame["budget"][account]
            close(reported["available"], budget["available"], (day, account))
            close(reported["wanted"], budget["wanted"], (day, account))
            close(reported["shortfall"], max(0, budget["wanted"] - budget["available"]), (day, account))
        times.day(day, buyers, sellers)
    footer = next(data)
    assert footer["complete"] and footer["day"] == 119 + header["days"] and next(data, None) is None
    assert footer["funds"] == header["funds"] and footer["rng"] == 197902706
    info = {k: header[k] for k in ("source", "engine", "master", "geography", "priority", "price_parameters", "order_fingerprint",
        "offer_fingerprint", "settings", "days", "seed", "start_day", "checkpoint_schema", "observation_schema", "opening_digest")}
    info.update({k: footer[k] for k in ("rng", "final_digest", "elapsed_usec")})
    info.update(sha256=hash_file(path), bytes=path.stat().st_size, max_mass_residual=peak,
        structure=structure, orders=region, trips=times.summary,
        negative_materials={k: v for k, v in margins.items() if v > 1}, checker_seconds=perf_counter() - started)
    if output:
        output.mkdir(parents=True, exist_ok=True)
        (output / "audit.json").write_text(json.dumps(info, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        (output / "trip_examples.json").write_text(json.dumps(times.examples, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        with (output / "city_product.csv").open("w", encoding="utf-8", newline="") as target:
            fields = sorted({k for row in aggregates.values() for k in row})
            writer = csv.writer(target, lineterminator="\n")
            writer.writerow(["city", "product", "province", "base", "regional", "reference", "reason", *fields])
            for (city, pid), row in sorted(aggregates.items()):
                price = header["structure"][city][pid]
                writer.writerow([city, pid, province[city], *(price[k] for k in ("base", "regional", "reference", "reason")),
                    *(round(row[k], 8) for k in fields)])
        with (output / "product_trips.csv").open("w", encoding="utf-8", newline="") as target:
            writer = csv.writer(target, lineterminator="\n")
            fields = ("pairs", "positive_one_way", "positive_round_trip")
            writer.writerow(["product", *fields])
            for pid, row in sorted(times.products.items()):
                writer.writerow([pid, *(row[k] for k in fields)])
    print(json.dumps(info, ensure_ascii=False))


def compare_households(full, mr2, output):
    _, provinces, _ = market_geography()
    sizes = {row["product_id"]: int(row["carry_size"]) for row in table(DATA / "economy_v1/products.csv")
        if row["carry_size"]}
    totals = {}
    headers = []
    for name, path in (("MR2", mr2), ("MR3", full)):
        series = records(path)
        h = next(series)
        assert h["detail"]
        headers.append(h)
        totals[name] = defaultdict(Counter)
        for day in range(h["start_day"] + 1, h["start_day"] + h["days"] + 1):
            row = next(series)
            assert row["day"] == day
            flows = unpack(row["flows"], h["columns"]["flows"])
            for (city, pid), flow in flows.items():
                for area in ("world", "Pilton") if provinces[city] == "Pilton" else ("world",):
                    result = totals[name][area]
                    result["household_consumed_capacity"] += sizes[pid] * sum(flow[field] for field in DESIRED)
                    result["substitute_used_capacity"] += sizes[pid] * (flow["current_substitute_used"] + flow["deferred_substitute_used"])
                    result["processing_output_capacity"] += sizes[pid] * flow["processing_output"]
            for column, metric in (("household_desired", "household_desired_capacity"),
                    ("household_repayment", "household_repay_requested_capacity")):
                for city, items in row[column].items():
                    for area in ("world", "Pilton") if provinces[city] == "Pilton" else ("world",):
                        totals[name][area][metric] += sum(sizes[pid] * quantity for pid, quantity in items.items())
        assert next(series)["complete"] and next(series, None) is None
    old, new = headers
    assert old["settings"]["market_reconstruction_mode"] == "purpose_orders_v1"
    for key in ("seed", "start_day", "days", "master", "geography", "stock", "funds"):
        assert old[key] == new[key], key
    assert {k: v for k, v in old["settings"].items() if k != "market_reconstruction_mode"} == {
        k: v for k, v in new["settings"].items() if k != "market_reconstruction_mode"}
    if output:
        (output / "mr2_comparison.json").write_text(json.dumps(totals, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(totals, ensure_ascii=False))


def trip_fixture():
    model = Trips({"a": 5, "b": 5}, {"a": "Pilton", "b": "Pilton"},
        [{"from": "a", "to": "b", "route_id": "ab", "toll": 1.0, "days": 2}])
    model.day(120, {"p": [("b", "b/household/p/buy", 20.0, 5, 5)]}, {"p": [("a", 10.0, 10)]})
    sample = model.examples["Pilton_internal"]
    assert sample["qty"] == 5 and sample["days"] == 2
    close(sample["freight"], 6.5125, "fixture")
    close(sample["sale_tax"], 3.0, "fixture")
    close(sample["one_way"], 40.4875, "fixture")
    close(sample["round_trip"], 35.2875, "fixture")
    model.day(121, {"q": [("b", "b/household/q/buy", 500.0, 3, 20)]}, {"q": [("a", 450.0, 10)]})
    assert model.examples["q"]["qty"] == 1
    print("MR-3 trip cost, tax, separate return and merchant cap/cash fixture OK")


def detail_parity(full, off):
    a, b = records(full), records(off)
    left, right = next(a), next(b)
    assert right["detail"] is False and left["detail"] is True and left["days"] == right["days"] == 8
    assert all(left[k] == v for k, v in right.items() if k != "detail")
    for _ in range(8):
        left, right = next(a), next(b)
        assert right.keys() == {"day", "funds", "digest"} and right == {k: left[k] for k in right}
    left, right = next(a), next(b)
    assert all(left[k] == v for k, v in right.items() if k != "elapsed_usec")
    assert next(a, None) is None and next(b, None) is None
    print("MR-3 full/off 8-day state and RNG identical")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("trace", type=Path, nargs="?")
    cli.add_argument("--fixture", action="store_true")
    cli.add_argument("--output", type=Path)
    cli.add_argument("--off", type=Path)
    cli.add_argument("--mr2", type=Path)
    args = cli.parse_args()
    if (args.off or args.mr2 or args.output) and not args.trace:
        cli.error("--off, --mr2 and --output require a trace")
    if args.fixture:
        trip_fixture()
    if args.trace:
        audit(args.trace, args.output)
    elif not args.fixture:
        cli.error("trace or --fixture required")
    if args.off:
        detail_parity(args.trace, args.off)
    if args.mr2:
        compare_households(args.trace, args.mr2, args.output)
