"""Audit the D-1 World from A0 and independent B/C reference calculations."""
import argparse
import csv
import json
import math
from collections import Counter, defaultdict
from pathlib import Path
from time import perf_counter

import gom_c02c_a_master_regression_check as legacy
from gom_c02c_b_production_check import Audit as ProductionAudit, Canonical as ProductionReference, compare
from gom_c02c_c_household_check import Reference as HouseholdReference, phase_audit, table_near, near, flat

BASE = "420e54165c5ba255c9787224a654ae7039768253"
DETAIL = Path("others/specs/gom_phase4c02c_adjustment_city_product_2026-12-07.txt")
START, DAYS = 120, 360
PRODUCTION = ("incoming", "base_output", "processing_output", "processing_input", "maintenance_used", "supplement_used")
HOUSEHOLD = ("current_normal_used", "current_substitute_used", "deferred_normal_used", "deferred_substitute_used")
SERVICE = ("business_used", "public_used")
FIELDS = (*PRODUCTION, *HOUSEHOLD, *SERVICE)
RESERVE = {"low": (2, 3), "standard": (3, 5), "high": (5, 10)}


class Definition:
    def __init__(self):
        self.production = ProductionReference()
        self.household = HouseholdReference()
        self.tables = self.household.tables
        self.products = {pid: row for pid, row in self.household.items.items()
                         if pid != "PR081" and row["initial_flow"] == "A"}
        self.ports = {row["city_id"]: row for row in self.tables["ports"]}
        self.warehouse = {row["city_id"]: row for row in self.tables["warehouses"]}
        road_degree = Counter(row[k] for row in self.tables["roads"] for k in ("from", "to"))
        self.claims = defaultdict(dict)
        self.nominal = {}
        for cid, city in self.household.cities.items():
            scales = {"warehouse_cap_300": float(self.warehouse.get(cid, {}).get("capacity", 0)) / 300,
                      "road_degree": road_degree[cid], "admin": float(city["admin_scale"]),
                      "port_level": float(self.ports.get(cid, {}).get("port_level", 0))}
            for row in self.tables["service_requirements"]:
                basis, pid, kind = row["scale_basis"], row["product_id"], row["kind"]
                qty = float(row["qty_per_scale"]) * scales[basis] / int(row["period_days"])
                if qty:
                    self.claims[cid, pid][f"{cid}:{basis}:{pid}:{kind}"] = (kind, qty)
            for pid in self.household.items:
                pair = cid, pid
                b = self.production.nominal.get(pair, {})
                base = b.get("base_output", 0.0)
                sup = base + b.get("processing_output", 0.0)
                inp = b.get("processing_input", 0.0)
                hh = self.household.nominal.get(pair, 0.0)
                business = b.get("maintenance_daily", 0.0) + b.get("supplement_daily", 0.0)
                public = 0.0
                for kind, q in self.claims.get(pair, {}).values():
                    if kind == "business":
                        business += q
                    else:
                        public += q
                h = self.household.items[pid]["decay_review"] == "H"
                need = math.fsum([inp, hh, business, public])
                target = max(sup * (2 if h else 3), need * (2 if h else 10))
                self.nominal[pair] = dict(s=sup, i=inp, h=hh, b=business, p=public, target=target, base=base)
        assert (len(self.household.items), len(self.products), len(self.household.cities), len(self.nominal)) == (93, 82, 24, 2232)

    def market(self, reserve):
        records, prices = {}, {}
        days = RESERVE[reserve]
        for pair, row in self.nominal.items():
            _, pid = pair
            sup, inp, hh, business, public = (row[x] for x in ("s", "i", "h", "b", "p"))
            if pid not in self.products or (sup <= 1e-9 and inp + business + public <= 1e-9 and hh < .02):
                continue
            product = self.products[pid]
            supply_days, demand_days = (2, 2) if product["decay_review"] == "H" else days
            quantity = max(sup * supply_days, math.fsum([inp, hh, business, public]) * demand_days)
            records[pair] = {"qty": quantity if product["origin"] != "I" else 0.0, "target": row["target"],
                             "prod": row["base"], "cons": hh}
            prices[pair] = float(product["base_price"])
        assert len(records) == 738
        return records, prices

    def first_due(self, schedule):
        keys = sorted({read[0] for read in self.production.maintenance.values()})
        offsets = {key: i for i, key in enumerate(keys)}
        return {key: START + (offsets[placement] % period if schedule == "phased_v1" else period - 1)
                for key, (placement, _, _, _, period) in self.production.maintenance.items()}


def initial_audit(model, header, schema=1):
    notes = header["initial"]
    reserve, schedule = notes["reserve"], notes["schedule"]
    stock, prices = model.market(reserve)
    assert notes["profile"] == "economy_v1" and notes["schema"] == schema and notes["turn"] == 0 and notes["day"] == 119
    compare(flat(notes["stock"]), stock, ("initial stock", reserve))
    table_near(flat(notes["price"]), prices, reserve)
    assert set(header["products"]) == model.products.keys()
    for pid, product in header["products"].items():
        row = model.products[pid]
        compare(product, dict(name=row["name"], base=float(row["base_price"]), size=int(row["carry_size"]),
                              logistics_class=row["logistics_class"], trade_channel=row["trade_channel"],
                              initial_flow="A", decay_review=row["decay_review"], origin=row["origin"]), (pid,))
    assert len(header["cities"]) == 24
    for cid, city in header["cities"].items():
        c = model.household.cities[cid]
        expected = int(c["legacy_rank"])
        assert city["name"] == c["name"] and city["province"] == c["province"]
        assert city["legacy_rank"] == expected and city["rank"] == int(c["rank_candidate"])
        assert notes["funds"]["public"][cid] == expected * 100
        assert notes["funds"]["private"][cid] == expected * 1000
    assert notes["funds"]["treasury"] == {} and notes["funds"]["player"] == 500
    assert sum(row["rank"] for row in header["cities"].values()) == 99
    assert sum(row["legacy_rank"] for row in header["cities"].values()) == 84
    assert len(header["routes"]) == 30 and len(header["ports"]) == 6 and len(header["warehouses"]) == 20
    assert {r["route_id"]: (r["from"], r["to"], r["days"], r["toll"]) for r in header["routes"]} == {
        r["route_id"]: (r["from"], r["to"], int(r["days"]), float(r["toll"])) for r in model.tables["roads"]}
    for cid, port in header["ports"].items():
        assert port["port_level"] == int(model.ports[cid]["port_level"])
    for cid, depot in header["warehouses"].items():
        assert depot["capacity"] == int(model.warehouse[cid]["capacity"])
    actual = flat(header["nominal"])
    compare(actual, model.nominal, ("A0 nominal",))
    count = 0
    maximum = dict.fromkeys(("s", "i", "h", "b", "p"), 0.0)
    with DETAIL.open() as f:
        for _ in range(3):
            next(f)
        for row in csv.DictReader(f):
            pair = row["city_id"], row["product_id"]
            ref = [float(row["base"]) + float(row["processing_output"]), float(row["processing_input"]),
                   float(row["household"]), float(row["business"]), float(row["public"])]
            for field, expected in zip(maximum, ref, strict=True):
                maximum[field] = max(maximum[field], near(actual[pair][field], expected, (pair, field), 2.999e-6))
            count += 1
    assert count == 2232
    first = model.first_due(schedule)
    assert len(first) == 235
    initial = notes["production"]
    assert "stock" not in initial and "stock" not in notes["household"]
    for key, value in first.items():
        row = initial["maintenance"][key]
        assert row["next_due_day"] == value and not row["cycle_started"] and row["cycle_fulfilled"] == 0
    place = {key.rsplit(":", 2)[0]: value for key, value in first.items()}
    assert len(place) == 151
    summary = dict(nominal_error=maximum, markets=len(stock), positive=sum(r["qty"] > 0 for r in stock.values()),
                   integer_qty=sum(r["qty"] >= 1 for r in stock.values()),
                   fractional_target=sum(r["target"] < 1 for r in stock.values()),
                   private=sum(notes["funds"]["private"].values()), initial_due=dict(Counter(place.values())))
    assert summary["fractional_target"] == 519 and summary["positive"] == 735 and summary["private"] == 84000
    summary.update(totals(model, {p: r["qty"] for p, r in stock.items()}))
    return summary


def totals(model, quantity):
    return {"qty": math.fsum(quantity.values()),
            "value": math.fsum(q * float(model.products[pid]["base_price"]) for (_, pid), q in quantity.items()),
            "capacity": math.fsum(q * float(model.products[pid]["carry_size"]) for (_, pid), q in quantity.items())}


class HouseholdAudit:
    def __init__(self, model):
        self.model = model
        self.plans = model.price_plans({})
        self.budgets = {key: row[1] for key, row in self.plans.items()}
        self.deferred = {}
        self.history = defaultdict(Counter)
        self.routes = defaultdict(Counter)

    def day(self, day, report, stock, prices=None):
        mm = self.model
        planned = self.plans if prices is None else mm.price_plans(prices)
        current_budgets = self.budgets if prices is None else {key: row[1] for key, row in planned.items()}
        records = {tuple(row[0].split(":")): row[1:] for row in report["classes"]}
        assert len(records) == len(planned) == len(report["classes"])
        current_lots = [row for row in report["lots"] if row[3] == "current"]
        old_lots = [row for row in report["lots"] if row[3] == "deferred"]
        assert len(report["lots"]) == len(current_lots) + len(old_lots)
        nc, sc, normal, targets, _ = phase_audit(mm, planned, current_budgets, stock, current_lots, False)
        available = {pair: max(0, q - normal.get(pair, 0) - targets.get(pair, 0)) for pair, q in stock.items()}
        budgets, plans = {}, {}
        for key, (u0, u, _, _) in planned.items():
            p = mm.policy[key[1]]
            old = self.deferred.get(key, 0)
            decay = old * p["decay_daily"]
            cap = u0 * p["cap_days"]
            eligible = min(cap, old - decay)
            budgets[key] = min(eligible, u * p["repay_daily_ratio"])
            plans[key] = (old, decay, old - decay - eligible, eligible, budgets[key], cap)
        np, sp, old_normal, old_targets, _ = phase_audit(mm, planned, budgets, available, old_lots, False)
        repayment = Counter()
        self.deferred = {}
        for key, (u0, u, index, shares) in planned.items():
            p = mm.policy[key[1]]
            old, decay, discarded, eligible, requested, cap = plans[key]
            repaid = np[key] + sp[key]
            unmet = max(0, u - nc[key] - sc[key])
            accrued = unmet * p["retain"]
            balance = max(0, eligible - repaid) + accrued
            closing = min(cap, balance)
            expected = [u0, u, index, nc[key], sc[key], unmet, old, decay, discarded, eligible, requested, cap,
                        repaid, accrued, closing, balance - closing, unmet - accrued, np[key], sp[key]]
            for i, (given, target) in enumerate(zip(records[key], expected, strict=True)):
                near(given, target, (day, key, i))
            if records[key][14] > 0:
                self.deferred[key] = records[key][14]
            for pid, share in shares.items():
                repayment[key[0], pid] += requested * share / mm.k[pid]
            row = self.history[key]
            row.update(desired=u, normal=nc[key], substitute=sc[key], unmet=unmet, repaid=repaid, accrued=accrued,
                       lost=unmet - accrued, decay=decay, discarded=discarded + balance - closing)
            row["deferred"] = closing
        for city, gid, tier, phase, src, dst, fulfillment, qty in report["lots"]:
            self.routes[city, gid, tier, phase, src, dst].update(fulfillment=fulfillment, quantity=qty)
        desired = mm.nominal if prices is None else mm.quantities(planned)
        table_near(flat(report["desired"]), desired, (day, "desired"))
        table_near(flat(report["repayment"]), repayment, (day, "repayment"))
        used = dict(zip(HOUSEHOLD, [normal, targets, old_normal, old_targets], strict=True))
        closing = {pair: max(0, q - old_normal.get(pair, 0) - old_targets.get(pair, 0))
                   for pair, q in available.items()}
        return closing, used


def audit_day(model, receipt, previous, production, household, first_due, item_summary, prices=None):
    day = receipt["day"]
    assert day >= START
    b_stock, b_fields = production.day(day - START, receipt["industry"], {}, first_due_days=first_due, components_only=True)
    c_stock, c_fields = household.day(day, receipt["household"], b_stock, prices)
    flows = flat(receipt["flows"])
    assert flows.keys() == previous.keys()
    expected_claims = {key for pair in model.claims for key in model.claims[pair]}
    assert receipt["service"].keys() == expected_claims
    worlds = defaultdict(list)
    max_error = 0.0
    opening = {}
    for pair, row in flows.items():
        assert all(math.isfinite(q) and q >= 0 for q in row.values())
        assert row["incoming"] == 0 and row["correction"] <= 1e-9
        near(row["opening"], previous[pair], (day, pair, "opening"))
        c_available = c_stock.get(pair, 0.0)
        claims = model.claims.get(pair, {})
        total = math.fsum(q for _, q in claims.values())
        ratio = min(1, c_available / total) if total else 1
        service_used = Counter()
        for key, (kind, qty) in claims.items():
            result = receipt["service"][key]
            assert result["city"] == pair[0] and result["product"] == pair[1] and result["kind"] == kind
            used = qty * ratio
            near(result["desired"], qty, (day, key, "service"))
            near(result["used"], used, (day, key, "service"))
            near(result["unmet"], qty - used, (day, key, "service"))
            service_used[kind + "_used"] += used
            item_summary[pair][kind + "_unmet"] += qty - used
        for fields in [b_fields, c_fields]:
            for field, values in fields.items():
                near(row[field], values.get(pair, 0.0), (day, pair, field))
        for key in SERVICE:
            near(row[key], service_used[key], (day, pair, key))
        near(row["closing"], max(0, c_available - math.fsum(service_used.values())), (day, pair, "closing"))
        net = math.fsum([row["opening"], -row["closing"], row["correction"],
                         *(row[key] if key in ("incoming", "base_output", "processing_output") else -row[key] for key in FIELDS)])
        worlds[pair[1]].append(net)
        max_error = max(max_error, abs(net))
        opening[pair] = row["closing"]
        item_summary[pair].update({k: row[k] for k in FIELDS})
        item_summary[pair]["stock"] = row["closing"]
    for values in worlds.values():
        max_error = max(max_error, abs(math.fsum(values)))
    assert max_error <= 1e-6 and receipt["max_residual"] <= 1e-6
    return opening, max_error


def output_table(path, fieldnames, rows):
    with path.open("w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)


def save_aggregate(folder, label, offset, model, market_items, household, industry):
    filename = folder / f"{label}-{offset}"
    item_rows = []
    for (cid, pid), row in model.nominal.items():
        pair = cid, pid
        item_rows.append({"city": cid, "product": pid, **row, **{field: market_items[pair].get(field, 0)
                         for field in (*FIELDS, "stock", "business_unmet", "public_unmet")}})
    output_table(Path(f"{filename}-markets.csv"), list(item_rows[0]), item_rows)
    groups = [dict(city=cid, group=g, tier=t, **m) for (cid, g, t), m in sorted(household.history.items())]
    output_table(Path(f"{filename}-groups.csv"), list(groups[0]), groups)
    routes = [dict(city=c, group=g, tier=t, phase=p, source=s, target=d, **m)
              for (c, g, t, p, s, d), m in sorted(household.routes.items())]
    output_table(Path(f"{filename}-substitutions.csv"),
                 ["city", "group", "tier", "phase", "source", "target", "fulfillment", "quantity"], routes)
    rows = [dict(placement=key, mean=m[0] / offset, minimum=m[1], ending=m[2])
            for key, m in sorted(industry.equipment.items())]
    output_table(Path(f"{filename}-equipment.csv"), list(rows[0]), rows)


def audit(model, path, aggregate):
    start = perf_counter()
    production = ProductionAudit(model.production)
    household = HouseholdAudit(model.household)
    item_summary = defaultdict(Counter)
    with path.open() as f:
        header = json.loads(next(f))
        summary = initial_audit(model, header)
        initial = header["initial"]
        first = model.first_due(initial["schedule"])
        old = {pair: row["qty"] for pair, row in flat(initial["stock"]).items()}
        largest = 0.0
        windows = {}
        hashes = []
        due_count = Counter()
        for offset in range(DAYS):
            receipt = json.loads(next(f))
            assert receipt["day"] == START + offset
            hashes.append(receipt["digest"])
            fixed = initial["funds"]
            assert receipt["funds"] == [fixed[k] for k in ("public", "private", "treasury", "player")]
            if not header["detail"]:
                continue
            production.closing = old.copy()
            old, error = audit_day(model, receipt, old, production, household, first, item_summary)
            largest = max(largest, error)
            for key, first_day in first.items():
                period = model.production.maintenance[key][4]
                if receipt["day"] >= first_day and (receipt["day"] - first_day) % period == 0:
                    due_count[key] += 1
            if offset + 1 in (120, 360):
                windows[offset + 1] = dict(totals(model, old), markets=len(old),
                    integer_qty=sum(q >= 1 for q in old.values()),
                    equipment_below_one=sum(q[-1] < 1 - 1e-9 for q in production.equipment.values()),
                    recipes_stopped=sum(row["nominal"] > 0 and row["output"] <= 1e-9 for row in receipt["industry"]["recipes"].values()),
                    deferred_keys=sum(q > 1e-9 for q in household.deferred.values()))
                save_aggregate(aggregate, path.stem, offset + 1, model, item_summary, household, production)
        end = json.loads(next(f))
        assert not f.readline()
    checkpoint = end["final"]
    assert checkpoint["day"] == 479 and checkpoint["turn"] == 0
    assert checkpoint["funds"] == initial["funds"] and checkpoint["price"] == initial["price"]
    assert checkpoint["production"]["last_day"] == 479 and checkpoint["household"]["last_day"] == 479
    if header["detail"]:
        assert set(due_count) == set(first) and set(due_count.values()) == {12}
        table_near({p: r["qty"] for p, r in flat(checkpoint["stock"]).items()}, old, ("final stock",), 1e-9)
        table_near({tuple(k.split(":")): q for k, q in checkpoint["household"]["deferred"].items()}, household.deferred, "final deferred")
        for key, row in checkpoint["production"]["maintenance"].items():
            compare(row, {field: receipt["industry"]["maintenance"][key][field] for field in row}, ("final maintenance", key))
    return (dict(run=path.stem, opening=summary, checkpoints=windows, max_residual=largest,
                 engine_s=end["elapsed_usec"] / 1e6, checker_s=round(perf_counter() - start, 3),
                 bytes=path.stat().st_size), hashes, end)


def compare_restored(standard, resumed):
    with standard.open() as a, resumed.open() as b:
        next(a)
        next(b)
        for i in range(DAYS):
            original, copy = (json.loads(next(f)) for f in (a, b))
            if i < 45:
                assert original["digest"] == copy["digest"]
                continue
            compare(original["flows"], copy["flows"], ("trial restore flows", i))
            compare(original["industry"], copy["industry"], ("trial restore production", i))
            compare(original["service"], copy["service"], ("trial restore service", i))
            left, right = original["household"], copy["household"]
            for r1, r2 in zip(left["classes"], right["classes"], strict=True):
                assert r1[0] == r2[0]
                for x, y in zip(r1[1:], r2[1:], strict=True):
                    near(x, y, ("trial restore household", i, r1[0]))
            a_lots, b_lots = ({tuple(row[:6]): row[6:] for row in r["lots"]} for r in (left, right))
            for key in a_lots.keys() | b_lots.keys():
                for x, y in zip(a_lots.get(key, [0, 0]), b_lots.get(key, [0, 0]), strict=True):
                    near(x, y, ("trial restore lot", i, key))


def main():
    p = argparse.ArgumentParser()
    commands = p.add_mutually_exclusive_group(required=True)
    commands.add_argument("--verify", type=Path)
    commands.add_argument("--regression", type=Path)
    commands.add_argument("--initial", type=Path)
    args = p.parse_args()
    if args.regression:
        legacy.BASE = BASE
        for label in legacy.RUNS:
            assert "SCRIPT ERROR:" not in (args.regression / (label + ".log")).read_text(), label
        legacy.verify(args.regression)
        return
    model = Definition()
    service = Path("data/economy_v1/service_requirements.csv")
    with service.open() as f:
        assert list(csv.DictReader(f)) == model.tables["service_requirements"]
    if args.initial:
        with args.initial.open() as f:
            print(json.dumps(initial_audit(model, json.loads(next(f)))))
        return
    paths = {name: args.verify / f"{name}.jsonl"
             for name in ("standard", "low", "high", "synchronized", "detail-off", "restored")}
    aggregate = args.verify / "aggregate"
    aggregate.mkdir(exist_ok=True)
    results = {}
    for name, path in paths.items():
        assert "SCRIPT ERROR:" not in path.with_suffix(".log").read_text(), name
        result, hashes, end = audit(model, path, aggregate)
        results[name] = hashes, end
        print(json.dumps(result), flush=True)
    hashes, end = results["standard"]
    off_hashes, off_end = results["detail-off"]
    restored_hashes, restored = results["restored"]
    assert hashes == off_hashes == restored_hashes and end["final"] == off_end["final"] == restored["final"]
    assert end["rng"] == off_end["rng"] == restored["rng"]
    left, right = end["final"].copy(), restored["final"].copy()
    table_near(left["household"].pop("deferred"), right["household"].pop("deferred"), "checkpoint deferred")
    compare(left, right, ("checkpoint restore",))
    compare_restored(paths["standard"], paths["restored"])
    print("360-day detail equality and 45+315 new-World checkpoint restoration OK", flush=True)


if __name__ == "__main__":
    main()
