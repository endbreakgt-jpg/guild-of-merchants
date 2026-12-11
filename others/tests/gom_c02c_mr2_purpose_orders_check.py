"""Verify MR-2 order observations and compare the shared economy with MR-1."""
import argparse
import csv
import json
import math
from collections import Counter, defaultdict
from pathlib import Path
from time import perf_counter

from gom_c02c_mr1_purpose_stock_check import Definition, close, hash_file, records, unpack

EPS = 1e-8
BASE_SHA = "aebf5b905aef073ad7c3893bbac9256f9921ef3eb1abdd8af077456a13b1a672"


def fields(columns, row):
    return dict(zip(columns, row, strict=True))


def address(key):
    return tuple(key.split("/"))


def window(item):
    if item["decay_review"] == "H":
        return 2
    if item["decay_review"] == "P":
        return 7
    if item["processing_input"] == "1":
        return 10
    if item["household_candidate"] == "0" and "1" in (
        item["business_requirement"], item["public_or_service_requirement"]
    ):
        return 21
    return 7


def road_graph(model):
    cities = model.household.cities
    distance = {c: {c: 0} for c in cities}
    adjacency = defaultdict(set)
    for road in model.tables["roads"]:
        a, b, days = road["from"], road["to"], int(road["days"])
        distance[a][b] = distance[b][a] = days
        adjacency[a].add(b)
        adjacency[b].add(a)
    for via in cities:
        for a in cities:
            if via not in distance[a]:
                continue
            for b, d in distance[via].items():
                cost = distance[a][via] + d
                distance[a][b] = min(distance[a].get(b, cost), cost)
    return distance, adjacency


def supply_sources(model, stock, distance, adjacency):
    available = defaultdict(dict)
    for (city, pid), row in stock.items():
        nominal = model.nominal[city, pid]
        fresh = model.products[pid]["decay_review"] == "H"
        structural = (nominal["s"] - sum(nominal[k] for k in ("i", "h", "b", "p"))) * (2 if fresh else 5) >= 1
        if row["purchase_limit"] or structural:
            available[pid][city] = row["purchase_limit"], structural
    lookup = {}
    for pid, offers in available.items():
        size = int(model.products[pid]["carry_size"])
        for city in distance:
            live = []
            structural = []
            qty = Counter()
            by_source = {}
            for src, (units, nominal) in offers.items():
                if city == src:
                    continue
                if src not in distance[city]:
                    qty["blocked_units"] += units
                elif size > 30:
                    qty["capacity_blocked_units"] += units
                else:
                    path = distance[city][src], src
                    if units:
                        live.append(path)
                        by_source[src] = units
                        qty["adjacent_units" if src in adjacency[city] else "remote_units"] += units
                    if nominal:
                        structural.append(path)
            candidates = live or structural
            travel, src = min(candidates) if candidates else (None, "")
            lookup[city, pid] = dict(kind="actual" if live else "structural" if structural else "unknown",
                                     city=src, lead=travel + 1 if candidates else (2 if model.products[pid]["decay_review"] == "H" else 5),
                                     distance=travel, reachable_sources=len(live), units_by_source=by_source,
                                     **{k: qty[k] for k in ("adjacent_units", "remote_units", "blocked_units", "capacity_blocked_units")})
    return lookup


def compare_header(left, right):
    assert left["mr1_opening_digest"] == right["opening_digest"]
    excluded = {"source", "scope", "checkpoint_schema", "order_schema", "order_columns", "order_fingerprint",
                "opening_order_book", "mr1_opening_digest", "opening_digest", "settings"}
    assert {k: v for k, v in left.items() if k not in excluded} == {k: v for k, v in right.items() if k not in excluded}
    assert {k: v for k, v in left["settings"].items() if k != "market_reconstruction_mode"} == {
        k: v for k, v in right["settings"].items() if k != "market_reconstruction_mode"
    }
    assert left["settings"]["market_reconstruction_mode"] == "purpose_orders_v1"
    assert right["settings"]["market_reconstruction_mode"] == "purpose_stock_v1"


def verify_lifecycle(previous, book, events, opening_book=False):
    assert not book["reservations"] and book["next_reservation"] == 1
    if opening_book:
        ids = [row["id"] for row in book["open"].values()]
        assert sorted(ids) == list(range(1, book["next_order"]))
        return
    assert book["day"] == previous["day"] + 1
    fresh = sorted(set(book["open"]) - set(previous["open"]))
    assert [book["open"][key]["id"] for key in fresh] == list(range(previous["next_order"], book["next_order"]))
    expected = {}
    for key in set(previous["open"]) | set(book["open"]):
        old = previous["open"].get(key)
        row = book["open"].get(key)
        if old and row:
            assert (old["id"], old["issued"]) == (row["id"], row["issued"])
            event = "grow" if row["open_qty"] > old["open_qty"] else "shrink" if row["open_qty"] < old["open_qty"] else "update"
        elif row:
            assert row["issued"] == book["day"]
            event = "open"
        else:
            event = "close"
        expected[key] = event, (row or old)["id"], (row or old)["issued"], row["open_qty"] if row else 0
    actual = {r["key"]: (r["kind"], r["id"], r["issued"], r["qty"]) for r in events}
    assert len(actual) == len(events) and expected == actual
    assert all(e["reason"] for e in events if e["kind"] == "close")


def expand_book(book, columns):
    return {**book, "open": {key: fields(columns, row) for key, row in book["open"].items()}}


def audit(path, baseline, destination, baseline_sha=None):
    started = perf_counter()
    data = records(path)
    old = records(baseline) if baseline else None
    h = next(data)
    assert (h["scope"], h["order_schema"], h["checkpoint_schema"], h["seed"]) == ("mr2_purpose_orders", 1, 4, 40401)
    assert h["days"] in (8, 120) and h["detail"]
    baseline_digest = hash_file(baseline) if baseline else None
    if old:
        expected_baseline = baseline_sha or (BASE_SHA if h["days"] == 120 else None)
        assert expected_baseline is None or baseline_digest == expected_baseline, (
            "MR-1 baseline SHA256", baseline_digest, expected_baseline
        )
        compare_header(h, next(old))
    model = Definition()
    distance, adjacency = road_graph(model)
    columns = h["order_columns"]
    previous = expand_book(h["opening_order_book"], columns["open"])
    verify_lifecycle(None, previous, [], True)
    stats = defaultdict(Counter)
    longevity = defaultdict(list)
    province = h["province"]
    for day in range(120, 120 + h["days"]):
        frame = next(data)
        if old:
            shared = {k: v for k, v in frame.items() if k not in ("orders", "digest")}
            base = {k: v for k, v in next(old).items() if k != "digest"}
            assert shared.keys() == base.keys(), day
            for key in shared:
                assert shared[key] == base[key], (day, key)
        assert frame["day"] == day and frame["funds"] == h["funds"]
        report = frame["orders"]
        inventory = unpack(frame["purpose"]["balances"], h["columns"]["balances"])
        mids = unpack(frame["price"], h["columns"]["price"])
        sources = supply_sources(model, inventory, distance, adjacency)
        book = expand_book(report["book"], columns["open"])
        events = [fields(columns["events"], row) for row in report["events"]]
        verify_lifecycle(previous, book, events)
        wanted = defaultdict(list)
        pair_use = defaultdict(Counter)
        by_offer = defaultdict(Counter)
        demand_by_city = defaultdict(Counter)
        today = {scope: Counter() for scope in ("world", "Pilton")}
        predicted = {}
        processes_reduced = set()
        for key, (prediction, source, obs, intent, multi) in report["buyers"].items():
            city, purpose, pid, side = address(key)
            pair = city, pid
            context = day, key
            f = fields(columns["forecast"], prediction)
            s = fields(columns["source"], source)
            o = fields(columns["observation"], obs)
            i = fields(columns["intent"], intent)
            expected = sources.get(pair)
            if expected is None:
                assert s["kind"] == "unknown" and not s["units_by_source"] and s["lead"] == (2 if model.products[pid]["decay_review"] == "H" else 5)
            else:
                assert s == expected, (context, s, expected)
            product = model.products[pid]
            fresh = product["decay_review"] == "H"
            assert side == "buy" and i["window"] == window(product)
            if purpose.startswith("industry:"):
                assert purpose.removeprefix("industry:") in model.production.placements
                assert purpose.removeprefix("industry:").startswith(city + ":")
            else:
                assert purpose in ("household", "business", "public")
            assert i["payer"] == (["city_public", city, "funds"] if purpose == "public" else ["city_private", city, ""])
            close(i["price"], mids.get(pair, {"mid": float(product["base_price"])})["mid"], context)
            assert o["registered"] == (pair in inventory)
            assert all(v == 0 for v in f["eta"].values())
            assert f["assigned"] == f["arrivals"] == f["end_owned"] == 0
            assert all(math.isfinite(f[k]) and f[k] >= 0 for k in (
                "requested", "deficit", "free", "local", "local_total", "free_opening", "raw", "lead_deficit"))
            close(f["requested"], math.fsum([f["deficit"], f["free"], f["local"]]), context)
            close(f["raw"], f["deficit"], context)
            close(f["free_opening"], inventory.get(pair, {}).get("free", 0), context)
            assert f["lead_deficit"] <= f["deficit"] + EPS
            assert f["trigger"] == (f["lead_deficit"] > 1e-9 or (f["lead_empty"] and f["raw"] > 1e-9))
            if f["first_short"] is not None:
                assert day < f["first_short"] <= day + s["lead"] + i["window"]
            if f["small_lot"]:
                assert not fresh and f["qty"] == 1 and 0 < f["raw"] < 1 and f["small_net"] >= 1 - EPS
            elif f["trigger"] or key in previous["open"]:
                assert f["qty"] == math.floor(f["raw"]) or abs(f["raw"] - (f["qty"] + 1)) < EPS, context
            else:
                assert f["qty"] == 0
            expected_price_qty = min(f["qty"], math.floor(h["funds"]["public" if purpose == "public" else "private"][city] / i["price"]))
            assert o["finance_limit"] == expected_price_qty
            available = s["adjacent_units"] + s["remote_units"]
            assert o["alternative_sources_limit"] == min(f["qty"], available)
            per_seller = {
                seller: min(expected_price_qty, units, 30 // int(product["carry_size"]))
                for seller, units in s["units_by_source"].items()
            }
            assert o["per_seller_limits"] == per_seller and o["reference_trip_limit"] == per_seller.get(s["city"], 0)
            assert o["same_city_sale"] == bool(inventory.get(pair, {}).get("purchase_limit", 0))
            if f["qty"]:
                predicted[key] = f["qty"]
                wanted["/".join(i["payer"])].append(f["qty"] * i["price"])
                demand_by_city[pid][city] += f["qty"]
            for key2 in ("free", "local"):
                pair_use[pair][key2] += f[key2]
            pair_use[pair]["free_opening"] = f["free_opening"]
            pair_use[pair]["local_total"] = f["local_total"]
            for scope in ("world", "Pilton") if province[city] == "Pilton" else ("world",):
                row = stats[scope, city, pid, purpose]
                row["open_days"] += bool(f["qty"])
                row["quantity"] += f["qty"]
                row["control_quantity"] += o["without_suppression_qty"]
                row["raw_sum"] += f["raw"]
                row["control_raw_sum"] += o["without_suppression_raw"]
                row["lead_deficit_sum"] += f["lead_deficit"]
                row["same_city_sale_days"] += bool(f["qty"] and o["same_city_sale"])
                row["control_open_days"] += bool(o["without_suppression_qty"])
                row["small_days"] += f["small_lot"]
                row["no_actual_source_days"] += bool(f["qty"] and s["kind"] != "actual")
                row["unregistered_open_days"] += bool(f["qty"] and not o["registered"])
                row["lead_deficit_days"] += bool(f["qty"] and f["lead_deficit"] > EPS)
                row["multi_small_days"] += multi is not None
                row["adjacent_open_days"] += bool(f["qty"] and s["adjacent_units"])
                row["remote_only_open_days"] += bool(f["qty"] and not s["adjacent_units"] and s["remote_units"])
                row["reference_trip_days"] += bool(o["reference_trip_limit"])
                row["capacity_weighted_quantity"] += f["qty"] * int(product["carry_size"])
                today[scope]["buy_orders"] += bool(f["qty"])
                today[scope]["sell_buy_overlap"] += bool(f["qty"] and o["same_city_sale"])
            if f["qty"] and s["city"] and s["kind"] == "actual":
                by_offer[pid, s["city"]][city] += 1
        for pair, used in pair_use.items():
            assert used["free"] <= used["free_opening"] + EPS and used["local"] <= used["local_total"] + EPS, (day, pair)
        for key, sell in report["sellers"].items():
            city, purpose, pid, side = address(key)
            units = inventory[city, pid]["purchase_limit"]
            assert purpose == "free" and side == "sell" and units >= 1
            predicted[key] = units
            s = fields(columns["sell"], sell)
            reachable = sum(q for dst, q in demand_by_city[pid].items()
                            if dst != city and dst in distance[city] and int(model.products[pid]["carry_size"]) <= 30)
            assert s["reachable_demand"] == reachable and s["same_city_demand"] == demand_by_city[pid][city]
            assert s["blocked_demand"] == sum(demand_by_city[pid].values()) - reachable - s["same_city_demand"]
            for scope in ("world", "Pilton") if province[city] == "Pilton" else ("world",):
                row = stats[scope, city, pid, purpose]
                row["open_days"] += 1
                row["quantity"] += units
                row["capacity_weighted_quantity"] += units * int(model.products[pid]["carry_size"])
                row["no_buyer_days"] += not reachable
        assert {address(k)[:3:2] for k in report["sellers"]} == {pair for pair, row in inventory.items() if row["purchase_limit"]}
        assert {k: v["open_qty"] for k, v in book["open"].items()} == predicted
        assert all(v["reserved"] == v["delivered"] == 0 for v in book["open"].values())
        assert wanted.keys() == report["budget"].keys()
        for account, costs in wanted.items():
            kind, city, _ = account.split("/")
            c = report["budget"][account]
            funds = h["funds"]["public" if kind == "city_public" else "private"][city]
            close(c["available"], funds, account)
            close(c["wanted"], math.fsum(costs), account)
            close(c["shortfall"], max(0, math.fsum(costs) - funds), account)
            for scope in ("world", "Pilton") if province[city] == "Pilton" else ("world",):
                today[scope]["short_accounts"] += c["shortfall"] > EPS
        for recipe, restriction in report["suppression"].items():
            _, city, pid, _, nominal, inputs = model.production.recipes[recipe]
            market = inventory.get((city, pid), {})
            surplus = market.get("sale_quantity", 0)
            rate = model.nominal[city, pid]["s"]
            w = window(model.products[pid])
            assert restriction["city"] == city and restriction["product"] == pid and restriction["window"] == w
            close(restriction["rate"], rate, recipe)
            close(restriction["surplus"], surplus, recipe)
            factor = min(1, max(0, 2 - surplus / rate / w))
            close(restriction["factor"], factor, recipe)
            assert factor < 1 + EPS and set(restriction["inputs"]) == set(inputs)
            for input_id, input_qty in inputs.items():
                row = restriction["inputs"][input_id]
                close(row["nominal"], nominal * input_qty, recipe)
                close(row["planned"], row["nominal"] * factor, recipe)
                for scope in ("world", "Pilton") if province[city] == "Pilton" else ("world",):
                    rec = stats[scope, city, input_id, restriction["purpose"]]
                    rec["suppressed_inputs_per_day_sum"] += row["nominal"] - row["planned"]
            processes_reduced.add((city, recipe))
        for key, daily in today.items():
            daily["overlapping_supplier_picks"] = sum(
                n for buyers in by_offer.values() for city, n in buyers.items()
                if sum(buyers.values()) > 1 and (key == "world" or province[city] == "Pilton")
            )
            daily["recipe_days_reduced"] = sum(1 for city, _ in processes_reduced if key == "world" or province[city] == "Pilton")
            longevity[key, "daily"].append(daily)
        for event in events:
            city, purpose, pid, side = address(event["key"])
            for scope in ("world", "Pilton") if province[city] == "Pilton" else ("world",):
                stats[scope, city, pid, purpose][event["kind"] + "_events"] += 1
                if event["kind"] == "close" and side == "buy":
                    age = day - event["issued"]
                    longevity[scope, "closed"].append(age)
                    stats[scope, city, pid, purpose]["closed_age_sum"] += age
        previous = book
    end = next(data)
    assert end["complete"] and end["day"] == h["days"] + h["start_day"] and end["rng"] == 197902706
    assert end["funds"] == h["funds"] and next(data, None) is None
    if old:
        base = next(old)
        assert next(old, None) is None and base["complete"] and base["day"] == end["day"]
        assert end["mr1_final_digest"] == base["final_digest"] and end["rng"] == base["rng"]
    result = dict(source=h["source"], days=h["days"], sha256=hash_file(path), baseline=baseline_digest,
                  bytes=path.stat().st_size, rng=end["rng"], final_digest=end["final_digest"], mr1_digest=end["mr1_final_digest"],
                  engine=h["engine"], master=h["master"], geography=h["geography"],
                  priority=h["priority"], order_fingerprint=h["order_fingerprint"],
                  elapsed=end["elapsed_usec"]/1e6, checker_seconds=perf_counter()-started)
    summaries = {}
    for scope in ("world", "Pilton"):
        totals = Counter()
        sales = Counter()
        live = [end["day"] - v["issued"] + 1 for key, v in previous["open"].items()
                if address(key)[3] == "buy" and (scope == "world" or province[address(key)[0]] == "Pilton")]
        for (group, _, _, purpose), row in stats.items():
            if group == scope:
                (sales if purpose == "free" else totals).update(row)
        daily = Counter()
        for row in longevity[scope, "daily"]:
            daily.update(row)
        closed = longevity[scope, "closed"]
        summaries[scope] = dict(
            buys={k: v for k, v in totals.items() if k not in ("quantity", "control_quantity", "suppressed_inputs_per_day_sum", "raw_sum", "control_raw_sum", "lead_deficit_sum")},
            sells={k: v for k, v in sales.items() if k != "quantity"}, daily=daily,
            closed_buy_orders=len(closed), mean_closed_lifetime=sum(closed)/len(closed) if closed else None,
            max_closed_lifetime=max(closed, default=0), active_buy_orders=len(live), max_active_age=max(live, default=0),
        )
    result["regions"] = summaries
    if destination:
        destination.mkdir(parents=True, exist_ok=True)
        by_product = defaultdict(Counter)
        for (scope, city, pid, purpose), row in stats.items():
            by_product[scope, pid, purpose.split(":")[0]].update(row)
        for filename, data_rows, axes in (
            ("world_city_product_purpose.csv", [(key[1:], row) for key, row in stats.items() if key[0] == "world"],
             ("city", "product", "purpose")),
            ("product_purpose.csv", list(by_product.items()), ("scope", "product", "purpose")),
        ):
            metrics = sorted({field for _, row in data_rows for field in row})
            with (destination / filename).open("w", encoding="utf-8", newline="") as target:
                writer = csv.writer(target, lineterminator="\n")
                writer.writerow((*axes, *metrics))
                for key, values in sorted(data_rows):
                    writer.writerow((*key, *(round(values[k], 10) for k in metrics)))
        (destination / "regions.json").write_text(json.dumps(summaries, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(result, ensure_ascii=False))


def compare_detail(full, off):
    first, second = records(full), records(off)
    a, b = next(first), next(second)
    assert a["detail"] and not b["detail"] and a["days"] == b["days"] == 8
    assert {k: v for k, v in a.items() if k != "detail"} == {k: v for k, v in b.items() if k != "detail"}
    for day in range(120, 128):
        a, b = next(first), next(second)
        assert b.keys() == {"day", "digest", "funds"}
        assert b["day"] == day and b == {k: a[k] for k in b}
    a, b = next(first), next(second)
    assert a["rng"] == b["rng"] and a["final_digest"] == b["final_digest"]
    assert next(first, None) is None and next(second, None) is None
    print("8 days: MR-2 detail full/off state and RNG identical")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("trace", type=Path)
    cli.add_argument("--baseline", type=Path)
    cli.add_argument("--baseline-sha", help="SHA256 of a reproduced MR-1 baseline")
    cli.add_argument("--off", type=Path)
    cli.add_argument("--output", type=Path)
    args = cli.parse_args()
    if args.baseline_sha and not args.baseline:
        cli.error("--baseline-sha requires --baseline")
    audit(args.trace, args.baseline, args.output, args.baseline_sha)
    if args.off:
        compare_detail(args.trace, args.off)
