"""Independent household reference and receipt audit from the A0 and C specifications."""
import argparse
import csv
import json
import math
import re
from collections import Counter, defaultdict
from pathlib import Path
from time import perf_counter

from gom_c02c_a_master_check import canonical_tables
import gom_c02c_a_master_regression_check as regression

BASE = "ec5fb0cee357a6a4ccaef703103f2da05fb9044b"
DETAIL = Path("others/specs/gom_phase4c02c_adjustment_city_product_2026-12-07.txt")
GUIDE = Path("others/specs/gom_household_substitution_guide_2026-12-08.txt")
PROFILE = Path("data/economy_v1/household")
SPEC = Path("others/specs/gom_phase4c02c_c_household_spec_2026-12-08.txt")
LUXURY = {"PR064", "PR032", "PR035", "PR087", "PR034", "PR079", "PR063"}
TIERS = ("low", "mid", "high")
START, DAYS = 120, 360
FLOWS = ("current_normal_used", "current_substitute_used", "deferred_normal_used", "deferred_substitute_used")
DEFERRED = ("old", "decay", "discard_open", "eligible", "requested", "cap", "repaid", "accrued",
            "closing", "discard_close", "lost_current")


def near(a, b, context, tolerance=1e-9):
    error = abs(a - b)
    assert math.isfinite(a) and math.isfinite(b) and error <= tolerance, (context, a, b, error)
    return error


def flat(data):
    return {(city, pid): qty for city, products in data.items() for pid, qty in products.items()}


def nest(rows):
    result = defaultdict(dict)
    for (city, pid), qty in rows.items():
        if qty:
            result[city][pid] = qty
    return dict(result)


def clamp(value, low, high):
    return max(low, min(high, value))


class Reference:
    def __init__(self):
        t = canonical_tables()
        self.tables = t
        self.items = {r["product_id"]: r for r in t["products"]}
        self.cities = {r["city_id"]: r for r in t["cities"]}
        profiles = {r["profile"]: r for r in t["consumer_profiles"]}
        self.groups = {r["group_id"]: r for r in t["demand_groups"]}
        self.members = defaultdict(dict)
        for row in t["demand_products"]:
            self.members[row["group_id"]][row["product_id"]] = row
        lines = SPEC.read_text().splitlines()
        start = next(i for i, line in enumerate(lines) if line.startswith("columns: group_id,substitute_cap,"))
        self.policy_rows = list(csv.DictReader([lines[start][9:]] + lines[start + 1:start + 24]))
        self.policy = {row["group_id"]: {k: float(v) for k, v in row.items() if k != "group_id"} for row in self.policy_rows}
        self.plans = {}
        for city, c in sorted(self.cities.items()):
            d = float(c["staple_dependency"])
            mix = profiles[c["consumer_profile"]]
            dependency = {"staple": d, "food": min(.95, d + .05), "season": .8 + (d - .4) * .15 / .55,
                          "drink": .6 + (d - .4) * .35 / .55, "cloth": .7 + (d - .4) * .25 / .55,
                          "hygiene": .9 + (d - .4) * .05 / .55, "fuel": .5 + (d - .4) * .45 / .55,
                          "home": .8 + (d - .4) * .15 / .55, "lux": 1.0}
            for gid, group in sorted(self.groups.items()):
                members = self.members[gid]
                shares = {p: float(m["mid_share_pct"]) for p, m in members.items()}
                for override in t["demand_overrides"]:
                    if override["group_id"] != gid:
                        continue
                    val = override["value"]
                    applies = d <= float(val) if override["selector"] == "staple_dependency_lte" else city in val.split("/")
                    if applies:
                        shares = dict(zip(override["product_order"].split("/"), map(float, override["shares_pct"].split("/")), strict=True))
                for tier in TIERS:
                    u0 = (float(c["population"]) * float(mix[tier + "_pct"]) * float(group["base_daily_fulfillment"])
                          * float(group[tier + "_mult"]) * dependency[group["dependency"]] / 100)
                    weights = {p: share * float(members[p][tier + "_preference"]) for p, share in shares.items()}
                    total = math.fsum(weights.values())
                    self.plans[city, gid, tier] = u0, {p: w / total if total else 0 for p, w in weights.items()}
        self.k = {p: float(m["fulfillment_per_unit"]) for group in self.members.values() for p, m in group.items()}
        self.nominal = self.quantities(self.price_plans({}))
        self.guidance()

    def guidance(self):
        guide = GUIDE.read_text()
        heads = re.findall(r"^(DG\d{2}) .*：不足代替上限(\d+)%$", guide, re.M)
        assert dict(heads) == {g: str(round(p["substitute_cap"] * 100)) for g, p in self.policy.items()}
        entries = re.findall(r"^  (.+)\((PR\d{3})\) \[([^\n]+)\]$", guide, re.M)
        assert len(entries) == 55
        expected = {}
        for group in self.members.values():
            for pid, row in group.items():
                p = self.items[pid]
                quality = "保留" if p["initial_flow"] == "F" else "高級" if pid in LUXURY else "通常"
                expected[pid] = (p["name"], self.k[pid], int(p["carry_size"]), float(p["base_price"]), float(row["mid_share_pct"]), quality)
        for name, pid, fields in entries:
            k, size, price, share, quality = fields.split(", ")
            assert expected.pop(pid) == (name, float(k), int(size), float(price), float(share), quality)
        assert not expected

    def price_plans(self, prices):
        result = {}
        for key, (u0, shares) in self.plans.items():
            city, gid, _ = key
            ratios = {p: clamp(prices.get((city, p), float(self.items[p]["base_price"])) / float(self.items[p]["base_price"]), .25, 4)
                      for p in shares}
            index = math.fsum(shares[p] * r for p, r in ratios.items()) or 1.0
            desired = u0 * clamp(index ** -self.policy[gid]["total_elasticity"], .25, 1.25)
            weights = {p: shares[p] * clamp(r ** -.7, .5, 2) for p, r in ratios.items()}
            adjusted = {}
            for luxury in (False, True):
                pids = [p for p in shares if (p in LUXURY) == luxury]
                total = math.fsum(weights[p] for p in pids)
                share = math.fsum(shares[p] for p in pids)
                adjusted.update({p: weights[p] * share / total if total else 0 for p in pids})
            result[key] = (u0, desired, index, adjusted)
        return result

    def quantities(self, plans):
        result = Counter()
        for (city, _, _), (_, need, _, shares) in plans.items():
            for p, share in shares.items():
                result[city, p] += need * share / self.k[p]
        return result

    def schedule(self):
        enough = self.nominal.copy()
        skew = enough.copy()
        for city in self.cities:
            for source, target in [("PR003", "PR017"), ("PR023", "PR024"), ("PR040", "PR059"), ("PR028", "PR027")]:
                skew[city, target] += enough[city, source] * self.k[source] * .75 / self.k[target]
                skew[city, source] = 0
            skew[city, "PR076"] *= .5
        # Only luxury wine is delivered to this city's drinks group.
        for ordinary in ("PR007", "PR015", "PR051"):
            skew["RE0024", "PR032"] += skew["RE0024", ordinary] * .5
            skew["RE0024", ordinary] = 0
        repayment = enough.copy()
        for (city, gid, _), (u0, shares) in self.plans.items():
            policy = self.policy[gid]
            for pid in shares:
                repayment[city, pid] += u0 * policy["repay_daily_ratio"] * shares[pid] / self.k[pid]
        price = {(city, "PR028"): float(self.items["PR028"]["base_price"]) * 2 for city in self.cities}
        price.update({(city, "PR076"): float(self.items["PR076"]["base_price"]) / 2 for city in self.cities})
        return {"enough": nest(enough), "skew": nest(skew), "recovery": nest(repayment), "prices": nest(price)}

    def nominal_check(self, actual):
        actual = flat(actual)
        assert set(actual) <= set(self.nominal)
        seen = set()
        max_error = exact = 0.0
        with DETAIL.open() as f:
            for _ in range(3):
                next(f)
            for row in csv.DictReader(f):
                key = row["city_id"], row["product_id"]
                assert key not in seen and key[0] in self.cities and key[1] in self.items
                seen.add(key)
                qty = actual.get(key, 0)
                max_error = max(max_error, near(qty, float(row["household"]), key, 2.999e-6))
                exact = max(exact, near(qty, self.nominal.get(key, 0), key))
        assert len(seen) == 2232
        near(math.fsum(float(row["population"]) for row in self.cities.values()), 46.8, "population")
        near(math.fsum(self.plans["RE0024", "DG01", tier][0] for tier in TIERS), 4.56, "capital staple")
        total = math.fsum(q * float(self.items[p]["base_price"]) for (_, p), q in actual.items())
        return {"detail_error": max_error, "exact_error": exact, "daily_value": total}

    def verify_tables(self):
        for name in ("demand_groups", "demand_products", "demand_overrides", "dependency_rules", "household_policy"):
            with (PROFILE / (name + ".csv")).open() as f:
                rows = list(csv.DictReader(f))
            expected = self.policy_rows if name == "household_policy" else self.tables[name]
            if name == "demand_products":
                expected = [dict(row, quality_tier=str(int(row["product_id"] in LUXURY))) for row in expected]
            assert rows == expected, name
        expected = dict(profile_id="economy_v1", household_schema=1, policy_id="household_v1", revision=1,
                        source_design_sha=BASE,
                        source_design_path="others/specs/gom_phase4c02c_master_canonical_2026-12-07.txt",
                        policy_source=SPEC.as_posix())
        assert json.loads((PROFILE / "metadata.json").read_text()) == expected


def inputs(schedule, scenario, offset):
    name = "enough" if scenario == "supplied" else "recovery" if scenario in ("recovery", "priced") and offset >= 180 else "skew"
    prices = schedule["prices"] if scenario == "priced" and 60 <= offset < 90 else {}
    return flat(schedule[name]), flat(prices)


def phase_audit(model, plans, budgets, opening, lots, no_substitution):
    wished = defaultdict(list)
    for key, budget in budgets.items():
        city, _, _ = key
        for pid, share in plans[key][3].items():
            wanted = budget * share / model.k[pid]
            wished[city, pid].append((key, wanted))
    fulfilled = Counter()
    remaining = {}
    normal = {}
    short = {}
    for pair, wishes in wished.items():
        total = math.fsum(w for _, w in wishes)
        current = opening.get(pair, 0.0)
        ratio = min(1, current / total) if total else 1
        normal[pair] = total * ratio
        remaining[pair] = max(0, current - normal[pair])
        for key, wanted in wishes:
            fulfilled[key] += wanted * ratio * model.k[pair[1]]
            short[key, pair[1]] = wanted * (1 - ratio) * model.k[pair[1]]
    quality_blocked = Counter()
    if not no_substitution:
        for (key, source), shortage in short.items():
            city, gid, _ = key
            if source not in LUXURY and shortage * model.policy[gid]["substitute_cap"] > 1e-9:
                quality_blocked[key] += sum(p in LUXURY and shares > 0 and remaining.get((city, p), 0) > 1e-9
                                            for p, shares in plans[key][3].items())
    origins = Counter()
    substituted = Counter()
    targets = Counter()
    for city, gid, tier, _, source, target, coverage, quantity in lots:
        key, pair = (city, gid, tier), (city, target)
        assert not no_substitution and coverage >= 0 and quantity >= 0 and source != target
        assert source in model.members[gid] and target in model.members[gid]
        assert model.items[target]["initial_flow"] != "F" and plans[key][3][target] > 0
        assert source in LUXURY or target not in LUXURY
        near(coverage, quantity * model.k[target], key)
        origins[key, source] += coverage
        substituted[key] += coverage
        targets[pair] += quantity
    for (key, source), qty in origins.items():
        assert qty <= short[key, source] * model.policy[key[1]]["substitute_cap"] + 1e-9, (key, source, qty)
    for pair, qty in targets.items():
        assert qty <= remaining[pair] + 1e-9
        remaining[pair] = max(0, remaining[pair] - qty)
    return fulfilled, substituted, normal, targets, quality_blocked


def table_near(actual, expected, context, tolerance=1e-9):
    peak = 0.0
    for key in actual.keys() | expected.keys():
        peak = max(peak, near(actual.get(key, 0), expected.get(key, 0), (context, key), tolerance))
    return peak


def audit(model, schedule, path, out):
    clock = perf_counter()
    actual_stock, deferred, max_error = {}, {}, 0.0
    snapshots, city_metrics, item_metrics, substitutions = {}, defaultdict(Counter), defaultdict(Counter), Counter()
    with path.open() as f:
        header = json.loads(next(f))
        scenario = header["scenario"]
        nominal = model.nominal_check(header["nominal"])
        profiles = {mode: model.price_plans(flat(schedule["prices"]) if mode else {}) for mode in (False, True)}
        for offset in range(DAYS):
            day, flows, classes, lots, wishes, wants_deferred = json.loads(next(f))
            assert day == START + offset
            incoming, prices = inputs(schedule, scenario, offset)
            opening = Counter(actual_stock) + Counter(incoming)
            plans = profiles[bool(prices)]
            current_budgets = {key: vals[1] for key, vals in plans.items()}
            current_lots = [row for row in lots if row[3] == "current"]
            old_lots = [row for row in lots if row[3] == "deferred"]
            assert len(lots) == len(current_lots) + len(old_lots)
            nc, sc, normal, targets, blocked_current = phase_audit(model, plans, current_budgets, opening, current_lots, scenario == "no-substitution")
            available = {pair: max(0, qty - normal.get(pair, 0) - targets.get(pair, 0)) for pair, qty in opening.items()}
            budgets, ledger, actual_classes = {}, {}, {}
            for row in classes:
                key = tuple(row[0].split(":"))
                assert key not in actual_classes and key in plans
                actual_classes[key] = row
            assert actual_classes.keys() == plans.keys()
            for key, (u0, u, index, shares) in plans.items():
                _, gid, _ = key
                p = model.policy[gid]
                old = deferred.get(key, 0)
                decay = old * p["decay_daily"]
                cap = u0 * p["cap_days"]
                eligible = min(cap, old - decay)
                budgets[key] = min(eligible, u * p["repay_daily_ratio"])
                ledger[key] = (old, decay, old - decay - eligible, eligible, budgets[key], cap)
            np, sp, old_normal, old_targets, blocked_deferred = phase_audit(model, plans, budgets, available, old_lots, scenario == "no-substitution")
            qty_deferred = Counter()
            deferred = {}
            for key, row in actual_classes.items():
                u0, u, index, shares = plans[key]
                p = model.policy[key[1]]
                old, decay, discarded, eligible, requested, cap = ledger[key]
                repaid = np[key] + sp[key]
                unmet = max(0, u - nc[key] - sc[key])
                accrued = unmet * p["retain"]
                balance = max(0, eligible - repaid) + accrued
                close = min(cap, balance)
                expected = [u0, u, index, nc[key], sc[key], unmet, old, decay, discarded, eligible, requested,
                            cap, repaid, accrued, close, balance - close, unmet - accrued, np[key], sp[key]]
                for a, b in zip(row[1:], expected, strict=True):
                    near(a, b, (day, key))
                max_error = max(max_error, near(row[15], math.fsum([row[7], -row[8], -row[9], -row[13], row[14], -row[16]]), (day, key)))
                if row[15] > 0:
                    deferred[key] = row[15]
                for pid, share in shares.items():
                    qty_deferred[key[0], pid] += requested * share / model.k[pid]
                summary = city_metrics[key]
                summary.update(dict(u0=u0, demand=u, normal=nc[key], substitute=sc[key], unmet=unmet,
                                    repaid=repaid, decayed=decay, lost=unmet - accrued, discarded=discarded + balance - close,
                                    price_suppressed=max(0, u0 - u), price_increased=max(0, u - u0),
                                    quality_blocked_current=blocked_current[key], quality_blocked_deferred=blocked_deferred[key]))
                summary["closing_deferred"] = row[15]
                if scenario == "supplied":
                    assert unmet < 1e-9 and close < 1e-9 and sc[key] < 1e-9
                if scenario in ("recovery", "priced") and offset >= 180:
                    assert unmet < 1e-9
            expected_wishes = model.quantities(plans)
            table_near(flat(wishes), expected_wishes, day)
            table_near(flat(wants_deferred), qty_deferred, day)
            balances = {}
            world = defaultdict(list)
            for city, pid, start, end, correction, *used in flows:
                pair = city, pid
                assert pair not in balances and pair in opening and end >= 0 and 0 <= correction <= 1e-9
                near(start, opening[pair], (day, pair))
                max_error = max(max_error, near(end, math.fsum([start, correction, *(-q for q in used)]), (day, pair)))
                expected = [normal.get(pair, 0), targets.get(pair, 0), old_normal.get(pair, 0), old_targets.get(pair, 0)]
                for actual, value in zip(used, expected, strict=True):
                    near(actual, value, (day, pair))
                balances[pair] = end
                world[pid].append(math.fsum([start, -end, correction, *(-q for q in used)]))
                item_metrics[pair].update(dict(zip(FLOWS, used, strict=True)))
            assert balances.keys() == opening.keys()
            for pair in expected_wishes.keys() | opening.keys():
                item_metrics[pair].update(incoming=incoming.get(pair, 0), desired=expected_wishes.get(pair, 0))
                item_metrics[pair]["stock"] = balances.get(pair, 0)
            actual_stock = {k: v for k, v in balances.items() if v > 0}
            max_error = max(max_error, max((abs(math.fsum(v)) for v in world.values()), default=0))
            for city, gid, tier, phase, source, target, units, qty in lots:
                if units > 0:
                    key = city, gid, tier, phase, source, target
                    substitutions[key, "fulfillment"] += units
                    substitutions[key, "quantity"] += qty
            if offset + 1 in (120, 360):
                snapshots[offset + 1] = {
                    "positive_deferred_keys": sum(q > 1e-9 for q in deferred.values()),
                    "substitution_pairs": len(substitutions) // 2,
                    "short_classes_on_day": sum(row[6] > 1e-9 for row in actual_classes.values()),
                    "quality_blocks": sum(m["quality_blocked_current"] + m["quality_blocked_deferred"] for m in city_metrics.values()),
                    "stock_rows": len(actual_stock),
                }
                write_csv(out / f"{path.stem}-{offset + 1}-groups.csv", ["city", "group", "class"], city_metrics)
                all_items = {(city, pid): item_metrics.get((city, pid), {})
                             for city in model.cities for pid in model.items}
                write_csv(out / f"{path.stem}-{offset + 1}-items.csv", ["city", "product"], all_items)
                routes = defaultdict(dict)
                for (key, field), amount in substitutions.items():
                    routes[key][field] = amount
                write_csv(out / f"{path.stem}-{offset + 1}-substitution.csv",
                          ["city", "group", "class", "phase", "source", "target"], routes)
        end = json.loads(next(f))
        assert not f.readline()
    state = end["state"]
    assert set(state) == {"schema_version", "profile_id", "household_schema", "policy_id", "revision",
                          "catalog_fingerprint", "start_day", "last_day", "deferred"}
    assert (state["start_day"], state["last_day"], state["schema_version"], state["revision"]) == (120, 479, 1, 1)
    table_near({tuple(k.split(":")): q for k, q in state["deferred"].items()}, deferred, "final deferred")
    table_near(flat(end["stock"]), actual_stock, "final stock")
    assert max_error < 1e-6
    if scenario == "skew":
        assert snapshots[360]["positive_deferred_keys"] > 0 and snapshots[360]["substitution_pairs"] > 0
    if scenario in ("recovery", "priced"):
        assert snapshots[360]["positive_deferred_keys"] == 0
    return dict(run=path.stem, nominal=nominal, checkpoints=snapshots, max_error=max_error, bytes=path.stat().st_size,
                godot_s=end["elapsed_usec"] / 1e6, checker_s=round(perf_counter() - clock, 3))


def write_csv(path, id_fields, rows):
    properties = sorted({key for row in rows.values() for key in row})
    with path.open("w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow([*id_fields, *properties])
        for ident, row in sorted(rows.items()):
            writer.writerow([*ident, *(row.get(key, 0) for key in properties)])


def compare_runs(directory):
    with (directory / "skew.jsonl").open() as a, (directory / "recovery.jsonl").open() as b, (directory / "recovery-restored.jsonl").open() as c:
        for f in (a, b, c):
            next(f)
        for i in range(DAYS):
            empty, continuous, restored = (next(f) for f in (a, b, c))
            if i < 180:
                assert empty == continuous, i
            if continuous == restored:
                continue
            left, right = (json.loads(line) for line in (continuous, restored))
            assert left[0] == right[0]
            for column, key_width in ((1, 2), (2, 1), (3, 6)):
                lm, rm = ({tuple(row[:key_width]): row[key_width:] for row in record[column]} for record in (left, right))
                for key in lm.keys() | rm.keys():
                    start, end = lm.get(key), rm.get(key)
                    if start is None:
                        start = [0] * len(end)
                    if end is None:
                        end = [0] * len(start)
                    for x, y in zip(start, end, strict=True):
                        near(x, y, ("restore", i, column, key))
            for column in (4, 5):
                table_near(flat(left[column]), flat(right[column]), ("restore", i, column))
    print("180-day common prefix and 45-day JSON restoration match", flush=True)


def main():
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--schedule", type=Path)
    mode.add_argument("--verify", type=Path)
    mode.add_argument("--regression", type=Path)
    args = parser.parse_args()
    if args.regression:
        regression.BASE = BASE
        for name in regression.RUNS:
            log = args.regression / (name + ".log")
            assert "SCRIPT ERROR:" not in log.read_text(), log
        regression.verify(args.regression)
        return
    model = Reference()
    model.verify_tables()
    schedule = model.schedule()
    if args.schedule:
        args.schedule.write_text(json.dumps(schedule))
        return
    out = args.verify / "aggregate"
    out.mkdir(exist_ok=True)
    for label in ("supplied", "skew", "no-substitution", "recovery", "recovery-restored", "priced"):
        print(json.dumps(audit(model, schedule, args.verify / (label + ".jsonl"), out)), flush=True)
    compare_runs(args.verify)


if __name__ == "__main__":
    main()
