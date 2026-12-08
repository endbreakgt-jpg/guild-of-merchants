"""Independent B verification using raw A0 sections, not the generated runtime CSV."""
import argparse
import csv
import json
import math
from collections import defaultdict
from pathlib import Path
from time import perf_counter

from gom_c02c_a_master_check import canonical_tables
import gom_c02c_a_master_regression_check as regression

START = 120
DAYS = 360
BASE = "210fdb1da26ddf32a555d83c8ee3dd2c1564af93"
DETAIL = Path("others/specs/gom_phase4c02c_adjustment_city_product_2026-12-07.txt")
SELF = dict(AGRICULTURE=.8, LIVESTOCK=.7, FORESTRY=.8, HUNTING=.9, FISHERY=.8, MINING=.6, QUARRYING=.7, SALT=.6)
SIGNS = dict(incoming=1, maintenance_used=-1, supplement_used=-1, base_output=1,
             processing_input=-1, processing_output=1)
SHORTAGES = ("maintenance_unmet", "maintenance_expired", "supplement_unmet", "supplement_unused",
             "processing_unmet", "processing_unused")
NOMINAL = ("base_output", "processing_output", "processing_input", "supplement_daily", "maintenance_daily")


def pairs(cell):
    return {pid: float(quantity) for pid, quantity in (part.split(":") for part in cell.split(";"))}


def collect(tables, names):
    return {row[names]: row for row in tables}


class Canonical:
    def __init__(self):
        tables = canonical_tables()
        self.cities = collect(tables["cities"], "city_id")
        self.products = collect(tables["products"], "product_id")
        base_types = collect(tables["base_types"], "type_id")
        recipe_definitions = {(r["type_id"], int(r["recipe_no"])): r for r in tables["recipes"]}
        self.base = {}
        self.placements = {}
        self.recipes = {}
        self.maintenance = {}
        self.supplements = {}
        self.nominal = defaultdict(lambda: dict.fromkeys(NOMINAL, 0.0))
        for kind in ("base", "processing"):
            for row in tables[kind + "_placements"]:
                city, typ = row["city_id"], row["type_id"]
                key = city + ":" + typ
                self.placements[key] = city
                scale, suitability, tech = (float(row[k]) for k in ("scale", "suitability", "technology"))
                multiplier = scale * suitability * tech
                if kind == "base":
                    source = row["grain_output_override_per_B"] if typ == "B_GRAIN" else base_types[typ]["outputs_per_B"]
                    outputs = {p: q * multiplier for p, q in pairs(source).items()}
                    self.base[key] = (city, outputs, SELF[base_types[typ]["category"]])
                    for p, q in outputs.items():
                        self.nominal[city, p]["base_output"] += q
                else:
                    for i, share in enumerate(row["recipe_share_pct"].split("/"), start=1):
                        r = recipe_definitions[typ, i]
                        pid, pct = r["output_pid"], float(share)
                        qty = (pct / 100) * float(r["base_output"]) * multiplier
                        inputs = pairs(r["inputs_per_output"])
                        self.recipes[f"{key}:{i}"] = (key, city, pid, pct, qty, inputs)
                        self.nominal[city, pid]["processing_output"] += qty
                        for p, ratio in inputs.items():
                            self.nominal[city, p]["processing_input"] += qty * ratio
                for r in tables["industry_requirements"]:
                    if r["type_id"] != typ:
                        continue
                    pid, period = r["product_id"], int(r["period_days"])
                    qty = float(r["qty_per_B"]) * scale
                    maintenance = r["kind"] == "maintenance"
                    field = "maintenance_daily" if maintenance else "supplement_daily"
                    self.nominal[city, pid][field] += qty / period
                    if maintenance:
                        self.maintenance[f"{key}:{pid}:maintenance"] = (key, city, pid, qty, period)
                    else:
                        self.supplements.setdefault(key, {})[pid] = qty / period
        assert (len(self.cities), len(self.products), len(self.base), len(self.placements), len(self.recipes)) == (24, 93, 84, 159, 97)
        warehouses = {r["city_id"]: float(r["capacity"]) for r in tables["warehouses"]}
        self.warehouse_business = defaultdict(float)
        for r in tables["service_requirements"]:
            if r["kind"] == "business":
                assert r["scale_basis"] == "warehouse_cap_300"
                for city, cap in warehouses.items():
                    self.warehouse_business[city, r["product_id"]] += cap / 300 * float(r["qty_per_scale"]) / int(r["period_days"])

    def supply(self, offset):
        amounts = defaultdict(dict)
        for (city, pid), row in self.nominal.items():
            q = row["processing_input"] + row["supplement_daily"]
            if q:
                amounts[city][pid] = q
        for _, city, pid, qty, period in self.maintenance.values():
            if (offset + 1) % period == 0:
                amounts[city][pid] = amounts[city].get(pid, 0) + qty
        return dict(amounts)


def flat(table):
    return {(c, p): value for c, rows in table.items() for p, value in rows.items()}


def pair_residual(row):
    expected = math.fsum([row["opening"], row["correction"], *(row[key] * sign for key, sign in SIGNS.items())])
    return abs(expected - row["closing"])


def compare(actual, expected, context, tolerance=1e-9):
    if isinstance(expected, dict):
        assert actual.keys() == expected.keys(), (context, actual.keys() ^ expected.keys())
        for key in expected:
            compare(actual[key], expected[key], (*context, key), tolerance)
    elif type(expected) in (float, int):
        assert type(actual) in (float, int) and math.isfinite(actual) and abs(actual - expected) <= tolerance, (context, actual, expected)
    else:
        assert type(actual) is type(expected) and actual == expected, (context, actual, expected)


def nominal_check(model, nominal):
    runtime = flat(nominal)
    max_diff = dict.fromkeys((*NOMINAL, "business_separated"), 0.0)
    seen = set()
    with DETAIL.open() as file:
        for _ in range(3):
            next(file)
        for row in csv.DictReader(file):
            key = row["city_id"], row["product_id"]
            assert key not in seen and key[0] in model.cities and key[1] in model.products
            seen.add(key)
            ours = runtime.get(key, dict.fromkeys(NOMINAL, 0.0))
            source = model.nominal.get(key, dict.fromkeys(NOMINAL, 0.0))
            compare(ours, source, key)
            for runtime_name, target in zip(NOMINAL[:3], ("base", "processing_output", "processing_input"), strict=True):
                error = abs(ours[runtime_name] - float(row[target]))
                assert error < 1e-6, (key, runtime_name, error)
                max_diff[runtime_name] = max(max_diff[runtime_name], error)
            error = abs(ours["supplement_daily"] + ours["maintenance_daily"] -
                        (float(row["business"]) - model.warehouse_business[key]))
            assert error < 1e-6, (key, "business", error)
            max_diff["business_separated"] = max(max_diff["business_separated"], error)
            for field in NOMINAL[3:]:
                max_diff[field] = max(max_diff[field], abs(ours[field] - source[field]))
            if key[1] == "PR081" or model.products[key[1]]["initial_flow"] == "F":
                assert not any(ours.values()), key
    assert len(seen) == 2232 and runtime.keys() <= seen
    return max_diff


def allocate(tasks, stock):
    """Group claims by city/product and independently recover per-task allocations."""
    grouped = defaultdict(list)
    for task, (city, claims) in tasks.items():
        for pid, qty in claims.items():
            if qty > 0:
                grouped[city, pid].append((task, qty))
    assigned = {task: dict.fromkeys(claims, 0.0) for task, (_, claims) in tasks.items()}
    for pair, claims in grouped.items():
        total = math.fsum(q for _, q in claims)
        ratio = min(1.0, stock.get(pair, 0.0) / total)
        for task, qty in claims:
            assigned[task][pair[1]] = qty * ratio
    return assigned


def min_fraction(claims, allocated):
    return min((allocated[pid] / q for pid, q in claims.items() if q), default=1.0)


def material_row(nominal, claim, allocated, used, daily=False):
    return {"nominal_daily" if daily else "nominal": nominal, "desired": claim, "allocated": allocated,
            "used": used, "unused": max(0.0, allocated - used), "unmet": max(0.0, claim - used)}


class Audit:
    def __init__(self, model):
        self.model = model
        self.closing = {}
        self.cycle_used = defaultdict(float)
        self.max_residual = 0.0
        self.max_correction = 0.0
        self.summary = defaultdict(lambda: defaultdict(float))
        self.equipment = {key: [0.0, 1.0, 1.0] for key in model.placements}

    def day(self, offset, report, incoming, *, first_due_days=None, components_only=False):
        day = START + offset
        assert report["day"] == day and report["ok"] is True
        model = self.model
        opening, incoming = self.closing, flat(incoming)
        stock = defaultdict(float, opening)
        fields = {"incoming": incoming}

        def post(field, entries):
            by_pair = defaultdict(list)
            for pair, q in entries:
                by_pair[pair].append(q)
            fields[field] = {p: math.fsum(values) for p, values in by_pair.items()}
            for pair, q in fields[field].items():
                stock[pair] = max(stock[pair] + q * SIGNS[field], 0.0)

        for key, q in incoming.items():
            stock[key] += q
        tasks, expired = {}, {}
        equipment = dict.fromkeys(model.placements, 1.0)
        for key, (_, city, pid, qty, period) in model.maintenance.items():
            first = first_due_days[key] if first_due_days is not None else START + period - 1
            expired[key] = 0.0
            if day >= first and (day - first) % period == 0:
                expired[key] = qty - self.cycle_used[key] if day > first else 0.0
                self.cycle_used[key] = 0.0
            tasks[key] = (city, {pid: qty - self.cycle_used[key] if day >= first else 0.0})
        assigned = allocate(tasks, stock)
        actual_maintenance = {}
        maintenance_used = []
        for key, (placement, city, pid, qty, period) in model.maintenance.items():
            used = assigned[key][pid]
            claim = tasks[key][1][pid]
            self.cycle_used[key] = min(qty, self.cycle_used[key] + used)
            first = first_due_days[key] if first_due_days is not None else START + period - 1
            started = day >= first
            fraction = self.cycle_used[key] / qty if started else 1.0
            equipment[placement] = min(equipment[placement], .5 + .5 * fraction)
            actual_maintenance[key] = dict(
                allocated=used, used=used, desired=claim, expired=expired[key], unmet=claim - used,
                cycle_started=started, next_due_day=first if not started else day + period - (day - first) % period,
                cycle_required=qty, cycle_fulfilled=self.cycle_used[key], fulfillment=fraction,
                remaining=qty - self.cycle_used[key] if started else 0.0, nominal_daily=qty / period,
            )
            maintenance_used.append(((city, pid), used))
        compare(report["maintenance"], actual_maintenance, (day, "maintenance"))
        compare(report["equipment"], equipment, (day, "equipment"))
        for key, values in self.equipment.items():
            coefficient = equipment[key]
            values[0] += coefficient
            values[1] = min(values[1], coefficient)
            values[2] = coefficient
        for key, row in report["maintenance"].items():
            _, city, pid, _, _ = model.maintenance[key]
            totals = self.summary[city, pid]
            totals["maintenance_unmet"] += row["unmet"]
            totals["maintenance_expired"] += row["expired"]
        post("maintenance_used", maintenance_used)

        tasks = {key: (model.placements[key], {pid: q * equipment[key] for pid, q in rules.items()})
                 for key, rules in model.supplements.items()}
        assigned = allocate(tasks, stock)
        actual_supplements, actual_base = {}, {}
        supplement_used, base_output = [], []
        for key, (city, nominal_outputs, self_supply) in model.base.items():
            claims = tasks.get(key, (city, {}))[1]
            allocation = assigned.get(key, {})
            fraction = min_fraction(claims, allocation)
            rate = equipment[key] * (self_supply + (1 - self_supply) * fraction)
            for pid, claim in claims.items():
                used = claim * fraction
                actual_supplements[f"{key}:{pid}:supplement"] = material_row(
                    model.supplements[key][pid], claim, allocation[pid], used, daily=True)
                supplement_used.append(((city, pid), used))
            outputs = {pid: q * rate for pid, q in nominal_outputs.items()}
            actual_base[key] = dict(equipment=equipment[key], supplement_fraction=fraction, rate=rate,
                                    nominal_outputs=nominal_outputs, outputs=outputs)
            base_output.extend(((city, pid), q) for pid, q in outputs.items())
        compare(report["supplements"], actual_supplements, (day, "supplements"))
        for key, row in report["supplements"].items():
            city, _, pid, _ = key.split(":")
            self.summary[city, pid]["supplement_unmet"] += row["unmet"]
            self.summary[city, pid]["supplement_unused"] += row["unused"]
        compare(report["base"], actual_base, (day, "base"))
        post("supplement_used", supplement_used)
        post("base_output", base_output)

        tasks = {rid: (city, {raw: nominal * equipment[pl] * qty for raw, qty in inputs.items()})
                 for rid, (pl, city, _, _, nominal, inputs) in model.recipes.items()}
        assigned = allocate(tasks, stock)
        actual_recipes = {}
        processing_input, processing_output = [], []
        for rid, (pl, city, pid, share, nominal, inputs) in model.recipes.items():
            claims = tasks[rid][1]
            allocation = assigned[rid]
            fraction = min_fraction(claims, allocation)
            desired = nominal * equipment[pl]
            produced = desired * fraction
            materials = {}
            for raw, ratio in inputs.items():
                used = produced * ratio
                materials[raw] = material_row(nominal * ratio, claims[raw], allocation[raw], used)
                processing_input.append(((city, raw), used))
            processing_output.append(((city, pid), produced))
            actual_recipes[rid] = dict(nominal=nominal, desired=desired, output=produced, input_fraction=fraction,
                                       product_id=pid, share_pct=share, equipment=equipment[pl], inputs=materials)
        compare(report["recipes"], actual_recipes, (day, "recipes"))
        for key, row in report["recipes"].items():
            city = model.recipes[key][1]
            for pid, material in row["inputs"].items():
                self.summary[city, pid]["processing_unmet"] += material["unmet"]
                self.summary[city, pid]["processing_unused"] += material["unused"]
        post("processing_input", processing_input)
        post("processing_output", processing_output)

        if components_only:
            return dict(stock), fields

        reported = flat(report["flows"])
        world = defaultdict(lambda: defaultdict(list))
        for key in stock.keys() | reported.keys():
            zero = dict.fromkeys(("opening", "closing", "correction", *SIGNS), 0.0)
            row = reported.get(key, zero)
            expected = dict(opening=opening.get(key, 0.0), closing=stock.get(key, 0.0),
                            correction=0.0, **{field: table.get(key, 0.0) for field, table in fields.items()})
            assert all(math.isfinite(q) and q >= 0 for q in row.values()), (day, key, row)
            compare(row, expected, (day, key), 1e-6)
            self.max_residual = max(self.max_residual, pair_residual(row))
            self.max_correction = max(self.max_correction, row["correction"])
            if key in reported:
                assert key[0] in model.cities and key[1] in model.products and key[1] != "PR081"
                assert model.products[key[1]]["initial_flow"] != "F"
                for field, q in row.items():
                    world[key[1]][field].append(q)
                    if field not in ("opening", "closing"):
                        self.summary[key][field] += q
        world = {pid: {key: math.fsum(values) for key, values in columns.items()} for pid, columns in world.items()}
        compare(report["world"], world, (day, "world"), 1e-6)
        for row in report["world"].values():
            self.max_residual = max(self.max_residual, pair_residual(row))
        assert self.max_residual <= 1e-6 and self.max_correction <= 1e-9
        self.closing = {pair: q for pair, q in stock.items() if q > 0}

        if report["day"] in (START + 119, START + 359):
            return dict(
                equipment_below_one=sum(value < 1 - 1e-9 for value in equipment.values()),
                recipes_below_nominal=sum(r["output"] < r["nominal"] - 1e-9 for r in actual_recipes.values()),
                stock_rows=len(self.closing),
            )
        return None


def run_audit(model, path, report_dir):
    started = perf_counter()
    audit = Audit(model)
    checkpoints = {}
    first_fully_recovered = None
    with path.open() as file:
        header = json.loads(next(file))
        assert header["days"] == DAYS and header["start"] == START
        scenario = header["scenario"]
        assert scenario in ("supplied", "empty", "recovery")
        nominal = nominal_check(model, header["nominal"])
        for offset in range(DAYS):
            receipt = json.loads(next(file))
            supplied = scenario == "supplied" or (scenario == "recovery" and offset >= 180)
            sample = audit.day(offset, receipt, model.supply(offset) if supplied else {})
            if sample:
                checkpoints[offset + 1] = sample
            if scenario == "supplied" or (scenario == "recovery" and offset >= 209):
                assert all(abs(m - 1) <= 1e-9 for m in receipt["equipment"].values())
                assert all(s["unmet"] <= 1e-9 for s in receipt["supplements"].values())
                assert all(abs(r["nominal"] - r["output"]) <= 1e-9 for r in receipt["recipes"].values())
                for rule in receipt["maintenance"].values():
                    assert rule["remaining"] <= 1e-9
                    if scenario == "supplied" or offset != 209:
                        assert rule["expired"] <= 1e-9
            if scenario == "recovery" and offset >= 180 and first_fully_recovered is None:
                if all(abs(m - 1) <= 1e-9 for m in receipt["equipment"].values()):
                    first_fully_recovered = START + offset
            if sample:
                write_aggregate(path, report_dir, audit, model, offset + 1)
        end = json.loads(next(file))
        state = end["state"]
        assert not file.readline()
    assert state["last_day"] == START + DAYS - 1 and state["start_day"] == START
    assert state["profile_id"] == "economy_v1" and state["profile_schema"] == 1
    assert state["schema_version"] == 1 and state["policy_id"] == "production_v1" and state["policy_revision"] == 1
    actual = flat(state["stock"])
    assert all(math.isfinite(q) and q > 0 for q in actual.values())
    for pair in actual.keys() | audit.closing.keys():
        compare(actual.get(pair, 0.0), audit.closing.get(pair, 0.0), ("final stock", pair), 1e-6)
    assert state["maintenance"].keys() == receipt["maintenance"].keys()
    for key, rule in state["maintenance"].items():
        expected = {k: receipt["maintenance"][key][k] for k in rule}
        compare(rule, expected, ("final maintenance", key))
    if scenario == "empty":
        assert checkpoints[360]["equipment_below_one"] > 0 and checkpoints[360]["recipes_below_nominal"] > 0
    return dict(run=path.stem, scenario=scenario, restored=header["restored"], nominal_max=nominal,
                residual_max=audit.max_residual, correction_max=audit.max_correction, checkpoints=checkpoints,
                first_fully_recovered_day=first_fully_recovered, bytes=path.stat().st_size,
                engine_seconds=end["elapsed_usec"] / 1e6, checker_seconds=round(perf_counter() - started, 3))


def write_aggregate(path, directory, audit, model, days):
    fields = ("incoming", "base_output", "processing_output", "processing_input",
              "supplement_used", "maintenance_used", "correction", *SHORTAGES)
    with (directory / f"{path.stem}-{days}.csv").open("w", newline="") as stream:
        writer = csv.writer(stream)
        writer.writerow(["city_id", "product_id", "days", *NOMINAL, *fields, "closing"])
        for city in sorted(model.cities):
            for pid in sorted(model.products):
                key = city, pid
                nominal = model.nominal.get(key, {})
                totals = audit.summary.get(key, {})
                writer.writerow([city, pid, days, *(nominal.get(f, 0) for f in NOMINAL),
                                 *(totals.get(f, 0) for f in fields), audit.closing.get(key, 0)])
    with (directory / f"{path.stem}-{days}-equipment.csv").open("w", newline="") as stream:
        writer = csv.writer(stream)
        writer.writerow(["placement", "days", "mean", "minimum", "ending"])
        for key, (total, minimum, end) in sorted(audit.equipment.items()):
            writer.writerow([key, days, total / days, minimum, end])


def compare_runs(empty, recovery, restored):
    with empty.open() as a, recovery.open() as b, restored.open() as c:
        for file in (a, b, c):
            next(file)
        for i in range(DAYS):
            baseline, recovered, resumed = (next(file) for file in (a, b, c))
            if i < 180:
                assert baseline == recovered, i
            if recovered == resumed:
                continue
            recovered, resumed = (json.loads(line) for line in (recovered, resumed))
            city_flows = flat(recovered.pop("flows")), flat(resumed.pop("flows"))
            world_flows = recovered.pop("world"), resumed.pop("world")
            compare(recovered, resumed, ("restore", i))
            zero = dict.fromkeys(("opening", "closing", "correction", *SIGNS), 0.0)
            for left, right in (city_flows, world_flows):
                for key in left.keys() | right.keys():
                    compare(left.get(key, zero), right.get(key, zero), ("restore", i, key))
        left, right = (json.loads(next(file))["state"] for file in (b, c))
        left_stock, right_stock = flat(left.pop("stock")), flat(right.pop("stock"))
        for pair in left_stock.keys() | right_stock.keys():
            compare(left_stock.get(pair, 0.0), right_stock.get(pair, 0.0), ("restored stock", pair))
        compare(left, right, ("restored state",))


def main():
    parser = argparse.ArgumentParser()
    actions = parser.add_mutually_exclusive_group(required=True)
    actions.add_argument("--schedule", type=Path)
    actions.add_argument("--verify", type=Path)
    actions.add_argument("--regression", type=Path)
    args = parser.parse_args()
    if args.regression:
        regression.BASE = BASE
        for name in regression.RUNS:
            log = args.regression / (name + ".log")
            assert "SCRIPT ERROR:" not in log.read_text(), log
        regression.verify(args.regression)
        return
    model = Canonical()
    if args.schedule:
        args.schedule.write_text(json.dumps([model.supply(i) for i in range(DAYS)]))
        return
    directory = args.verify
    report_dir = directory / "aggregates"
    report_dir.mkdir(exist_ok=True)
    paths = [directory / (name + ".jsonl") for name in ("supplied", "empty", "recovery", "recovery-restored")]
    for path in paths:
        print(json.dumps(run_audit(model, path, report_dir)), flush=True)
    compare_runs(*paths[1:])
    print("All 2,232 nominal rows, 360-day runs, 180-day common prefix and 45-day restoration match.")


if __name__ == "__main__":
    main()
