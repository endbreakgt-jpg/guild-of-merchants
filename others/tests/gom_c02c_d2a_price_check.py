"""Independently verify D-2a prices and D-1/C quantities, then summarize diagnostics."""
import argparse
import csv
import json
import math
from collections import Counter, defaultdict, deque
from pathlib import Path
from time import perf_counter

import gom_c02c_d1_market_check as market

BASE = "c623859621bbcd4ae3f10168e00da18a6f67a912"
ALPHA = dict(fresh=.40, food=.15, textile=.08, metal=.03, spice_dye=.05, other=.10)
K = dict(local_v1=.25, local_sensitive_v1=.75)
FUNDS = ("public", "private", "treasury", "player")
KEEP = 60


def price_classes(model):
    with Path("data/economy_v1/products.csv").open() as stream:
        products = {r["product_id"]: r for r in csv.DictReader(stream)
                    if r["initial_flow"] == "A" and r["product_id"] != "PR081"}
    with Path("data/economy_v1/household/demand_products.csv").open() as stream:
        groups = {r["product_id"]: int(r["group_id"][2:]) for r in csv.DictReader(stream)}
    metal = {"PR019", "PR020", "PR036", "PR052", "PR055", "PR056", "PR069", "PR078"}
    spices = {"PR026", "PR033"}
    classes = {}
    for pid, row in products.items():
        group = groups.get(pid)
        if row["decay_review"] == "H":
            name = "fresh"
        elif group in range(1, 9):
            name = "food"
        elif group in (12, 13):
            name = "textile"
        elif pid in metal:
            name = "metal"
        elif pid in spices:
            name = "spice_dye"
        else:
            name = "other"
        classes[pid] = name
    assert classes.keys() == model.products.keys()
    assert Counter(classes.values()) == dict(fresh=11, food=15, textile=6, metal=8, spice_dye=2, other=40)
    return classes


def read_trace(path):
    with path.open() as stream:
        while line := stream.readline():
            yield json.loads(line)


def assert_log(folder, label):
    log = (folder / f"{label}.log").read_text()
    assert "SCRIPT ERROR:" not in log and "Assertion failed" not in log, label


def state_identity(first, second):
    assert first[0] == second[0] and first[1]["final"] == second[1]["final"]
    assert first[1]["rng"] == second[1]["rng"]


def check_fixed(model, folder, aggregate):
    paths = [folder / f"{name}.jsonl" for name in ("base-fixed", "fixed")]
    for path in paths:
        assert_log(folder, path.stem)
    baseline, implementation = map(read_trace, paths)
    assert next(baseline) == next(implementation)
    for left, right in zip(baseline, implementation, strict=True):
        left.pop("elapsed_usec", None)
        right.pop("elapsed_usec", None)
        assert left == right, left.get("day")
    record, hashes, end = market.audit(model, paths[1], aggregate)
    print(json.dumps(record), flush=True)
    label = "fixed-off-restored"
    assert_log(folder, label)
    _, restored_hashes, restored_end = market.audit(model, folder / f"{label}.jsonl", aggregate)
    state_identity((hashes, end), (restored_hashes, restored_end))
    return hashes, end


def pressure(qty, target, k):
    excess = 1 - qty / target if target else 0
    return max(0, excess), min(2, max(.5, 1 + k * excess))


def initialize(model, header, classes):
    initial = header["initial"]
    policy = header["price_policy"]
    expected = {"policy": policy, "k": K[policy], "classes": classes, "alpha": ALPHA, "history_length": KEEP,
                "min_ratio": .5, "max_ratio": 2, "ema_alpha": .3, "base_spread": .10, "shortage_spread": .10,
                "min_spread": .04, "max_spread": .30}
    assert header["price_parameters"] == expected
    assert (header["profile"], header["observation_schema"], header["seed"], header["start_day"]) == ("economy_v1", 1, 40401, 119)
    assert initial["schema"] == 2 and initial["price_policy"] == policy
    assert initial["day"] == initial["price_state"]["day"] == 119
    assert "stock" not in initial["production"]
    market.initial_audit(model, header, schema=2)
    stock = market.flat(initial["stock"])
    previous = market.flat(initial["price"])
    price_state = market.flat(initial["price_state"]["rows"])
    assert previous.keys() == price_state.keys() == stock.keys()
    ema = {}
    history = {}
    for pair, current in previous.items():
        market.near(current, float(model.products[pair[1]]["base_price"]), pair)
        ema[pair], _ = pressure(stock[pair]["qty"], stock[pair]["target"], K[policy])
        market.near(price_state[pair]["ema"], ema[pair], pair)
        assert price_state[pair]["history"] == {"119": current}
        history[pair] = deque([(119, current)], maxlen=KEEP)
    return stock, previous, ema, history


def check_prices(model, receipt, stock, previous, ema, history, k, classes, diagnostics):
    day = receipt["day"]
    actual = market.flat(receipt["prices"])
    assert actual.keys() == previous.keys()
    for pair, row in actual.items():
        category = classes[pair[1]]
        base = float(model.products[pair[1]]["base_price"])
        target = model.nominal[pair]["target"]
        qty = stock[pair]
        opening = previous[pair]
        shortage, ratio = pressure(qty, target, k)
        wanted = base * ratio
        moving = .7 * ema[pair] + .3 * shortage
        mid = (1 - ALPHA[category]) * opening + ALPHA[category] * wanted
        spread = max(.04, min(.30, .10 + .10 * moving))
        expected = dict(opening_mid=opening, mid=mid, ema=moving, spread=spread,
                        bid=max(1, mid * (1 - spread / 2)), ask=max(1, mid * (1 + spread / 2)),
                        target=target, qty=qty, local_target=wanted, shortage=shortage)
        assert row.keys() == expected.keys()
        for field, value in expected.items():
            market.near(row[field], value, (day, pair, field))
        assert .5 * base - 1e-9 <= row["mid"] <= 2 * base + 1e-9
        assert 0 <= row["ema"] <= 1 and row["bid"] <= row["mid"] <= row["ask"]
        previous[pair] = row["mid"]
        ema[pair] = row["ema"]
        history[pair].append((day, row["mid"]))
        summary = diagnostics[pair]
        summary.update(empty_days=int(qty <= 1e-9), surplus_days=int(qty > target + 1e-9),
                       floor_target_days=int(ratio == .5))
        summary["max_daily_move_pct_base"] = max(summary["max_daily_move_pct_base"], 100 * abs(row["mid"] - opening) / base)
        summary["end_mid_ratio"] = row["mid"] / base
        summary["end_stock"] = qty
        summary["end_ema"] = row["ema"]
        summary["target_units"] = target
        summary["end_floor_target"] = int(ratio == .5)
        summary["end_empty"] = int(qty <= 1e-9)


def check_local(model, folder, label, aggregate):
    start = perf_counter()
    assert_log(folder, label)
    path = folder / f"{label}.jsonl"
    rows = read_trace(path)
    header = next(rows)
    classes = price_classes(model)
    initial, prices, ema, history = initialize(model, header, classes)
    old = {pair: r["qty"] for pair, r in initial.items()}
    first_due = model.first_due("phased_v1")
    industry = market.ProductionAudit(model.production)
    household = market.HouseholdAudit(model.household)
    items, diagnostics = defaultdict(Counter), defaultdict(Counter)
    peak, hashes, windows = 0, [], {}
    policy = header["price_policy"]
    for date in range(120, 480):
        receipt = next(rows)
        assert (receipt["day"], receipt["phase"]) == (date, "after_core_commit")
        hashes.append(receipt["digest"])
        assert receipt["funds"] == [header["initial"]["funds"][f] for f in FUNDS]
        if not header["detail"]:
            assert set(receipt) == {"day", "phase", "digest", "funds"}
            continue
        industry.closing = old.copy()
        old, err = market.audit_day(model, receipt, old, industry, household, first_due, items, prices)
        peak = max(peak, err)
        check_prices(model, receipt, old, prices, ema, history, K[policy], classes, diagnostics)
        if date in (239, 479):
            elapsed = date - 119
            market.save_aggregate(aggregate, label, elapsed, model, items, household, industry)
            price_table = [dict(city=cid, product=pid, price_class=classes[pid], **record)
                           for (cid, pid), record in sorted(diagnostics.items())]
            market.output_table(aggregate / f"{label}-{elapsed}-prices.csv", list(price_table[0]), price_table)
            ratios = sorted(row["end_mid_ratio"] for row in diagnostics.values())
            groups = Counter()
            for key, values in household.history.items():
                groups.update(values)
                base_need = model.household.plans[key][0]
                groups["baseline"] += base_need * elapsed
            windows[elapsed] = dict(
                stock=market.totals(model, old),
                end_mid_ratio=[ratios[0], ratios[len(ratios)//2], ratios[-1]],
                end_empty=sum(r["end_empty"] for r in diagnostics.values()),
                end_floor_target=sum(r["end_floor_target"] for r in diagnostics.values()),
                end_surplus=sum(r["end_stock"] > r["target_units"] + 1e-9 for r in diagnostics.values()),
                subunit_targets=sum(r["target_units"] < 1 for r in diagnostics.values()),
                empty_market_days=sum(r["empty_days"] for r in diagnostics.values()),
                floor_target_days=sum(r["floor_target_days"] for r in diagnostics.values()),
                max_move_pct_base=max(r["max_daily_move_pct_base"] for r in diagnostics.values()),
                households=groups,
                equipment_below_one=sum(q[-1] < 1 - 1e-9 for q in industry.equipment.values()),
                recipes_stopped=sum(r["nominal"] > 0 and r["output"] <= 1e-9 for r in receipt["industry"]["recipes"].values()),
            )
    end = next(rows)
    assert next(rows, None) is None
    final = end["final"]
    assert final["day"] == final["price_state"]["day"] == final["production"]["last_day"] == final["household"]["last_day"] == 479
    assert final["turn"] == 0 and final["funds"] == header["initial"]["funds"]
    assert final["price_fingerprint"] == header["initial"]["price_fingerprint"]
    if header["detail"]:
        assert market.flat(final["price"]) == prices
        for pair, state in market.flat(final["price_state"]["rows"]).items():
            assert state["ema"] == ema[pair]
            assert state["history"] == {str(d): mid for d, mid in history[pair]}
        market.table_near({p: r["qty"] for p, r in market.flat(final["stock"]).items()}, old, "final stock")
        market.table_near({tuple(k.split(":")): q for k, q in final["household"]["deferred"].items()},
                          household.deferred, "final deferred")
    print(json.dumps(dict(run=label, policy=policy, windows=windows, max_residual=peak if header["detail"] else None,
                          engine_s=end["elapsed_usec"] / 1e6, checker_s=round(perf_counter() - start, 3),
                          bytes=path.stat().st_size)), flush=True)
    return hashes, end


def checks(folder):
    aggregate = folder / "aggregate"
    aggregate.mkdir(exist_ok=True)
    model = market.Definition()
    fixed = check_fixed(model, folder, aggregate)
    local, sensitive, off, restored = [check_local(model, folder, label, aggregate)
                                        for label in ("local", "sensitive", "off", "restored")]
    for repeat in (off, restored):
        state_identity(local, repeat)
    assert local[1]["rng"] == sensitive[1]["rng"] == fixed[1]["rng"]
    first = read_trace(folder / "local.jsonl")
    second = read_trace(folder / "restored.jsonl")
    next(first)
    next(second)
    for left, right in zip(first, second, strict=True):
        left.pop("elapsed_usec", None)
        right.pop("elapsed_usec", None)
        assert left == right, left.get("day")
    day_one = []
    for path in (folder / "fixed.jsonl", folder / "local.jsonl", folder / "sensitive.jsonl"):
        stream = read_trace(path)
        next(stream)
        day_one.append(next(stream))
    for field in ("household", "flows", "industry", "service"):
        assert day_one[0][field] == day_one[1][field] == day_one[2][field], field
    assert local[1]["final"]["household"] != sensitive[1]["final"]["household"]
    print("360 daily states and RNG match with detail off and new-World exact restore; all restored receipts match.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--verify", type=Path)
    group.add_argument("--regression", type=Path)
    args = parser.parse_args()
    if args.verify:
        checks(args.verify)
    else:
        market.legacy.BASE = BASE
        for label in market.legacy.RUNS:
            assert_log(args.regression, label)
        market.legacy.verify(args.regression)


if __name__ == "__main__":
    main()
