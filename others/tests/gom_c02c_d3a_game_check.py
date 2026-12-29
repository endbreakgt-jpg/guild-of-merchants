"""Verify sandbox ledgers and compare D-3a runs with the existing D-2c format."""
import argparse
from collections import Counter
import hashlib
import json
import math
from pathlib import Path


POSITIVE = ("incoming", "base_output", "processing_output", "correction")
NEGATIVE = (
    "processing_input", "maintenance_used", "supplement_used", "current_normal_used",
    "current_substitute_used", "deferred_normal_used", "deferred_substitute_used",
    "business_used", "public_used",
)


def near(a, b, context):
    assert math.isfinite(a) and math.isfinite(b) and abs(a - b) <= 1e-6, (context, a, b)


def read(path):
    with path.open(encoding="utf-8") as file:
        header = json.loads(next(file))
        days = [json.loads(next(file)) for _ in range(header["days"])]
        footer = json.loads(next(file))
        assert not file.read() and "rng" in footer
    assert len(days) == header["days"]
    return header, days, footer


def keys_total(table):
    return math.fsum(table.values())


def verify(header, days, footer):
    assert header["schema"] == 1 and header["seed"] == 40401
    previous_mass = header["mass"]
    previous_cash = 500
    cargo = Counter()
    sizes = header.get("sizes", {})
    counts = Counter()
    money = Counter()
    rejects = Counter()
    opportunities = Counter()
    previous_move = None
    position = header["position"]
    cities = {position}
    last_cash = {}
    ages = []
    biggest_residual = 0
    initial_total = keys_total(header["funds"])
    near(initial_total, 94700, "opening funds")
    assert header["position"] == "RE0001" and header["cap"] == 40
    for expected_day, day in enumerate(days, 120):
        assert day["day"] == expected_day
        assert all(math.isfinite(n) and n >= 0 for n in day["funds"].values())
        near(keys_total(day["funds"]), initial_total, expected_day)
        for event in day["actions"]:
            kind = event["kind"]
            counts[kind] += 1
            assert event["day"] == expected_day - 1
            assert event["city"] == position and previous_move is None
            if kind == "opportunity":
                ages.append(event["arrives"] - event["observed_day"])
                opportunities[(event["city"], event["dest"], event["pid"], event["source"])] += 1
                assert event["observed_day"] <= event["received_day"] <= event["day"]
                if event["source"] == "weekly":
                    assert event["received_day"] - event["observed_day"] == 7
                assert event["estimate"] > 0
                continue
            if kind == "no_route":
                assert event["reasons"]
                continue
            if kind == "rejected_sell":
                rejects[event["reason"]] += 1
                continue
            receipt = event["receipt"]
            assert receipt["ok"]
            near(previous_cash, event["cash_before"], (expected_day, kind))
            accounts = event["funds_before"].copy()
            for source, destination, amount, reason in receipt["legs"]:
                assert math.isfinite(amount) and amount >= 0 and reason
                accounts["/".join(source)] -= amount
                accounts["/".join(destination)] += amount
            for account, value in accounts.items():
                near(value, event["funds_after"][account], (expected_day, account))
            if kind == "move":
                assert previous_move is None and event["arrives"] > event["day"]
                previous_move = event
                assert dict(+cargo) == event["cargo"]
                money["travel"] += event["fare"]
                expected_cash = previous_cash - event["fare"]
            else:
                assert previous_move is None and kind in {"buy", "sell"}
                pid, qty = event["pid"], event["qty"]
                assert qty == int(qty) > 0 and receipt["qty"] == qty
                near(receipt["gross"], qty * event["unit_price"], (expected_day, "unit price"))
                near(receipt["tax"], receipt["gross"] * event["tax_rate"], (expected_day, "tax rate"))
                assert qty <= event["limit"]
                near(receipt["gross"], receipt["net"] + receipt["tax"], (expected_day, "tax"))
                assert event["cargo_before"] == cargo[pid]
                delta = qty if kind == "buy" else -qty
                cargo[pid] += delta
                assert cargo[pid] >= 0 and event["cargo_after"] == cargo[pid]
                near(event["market_after"], event["market_before"] - delta, (expected_day, pid, "local market"))
                assert event["market_after"] >= 0
                if kind == "buy":
                    money["purchases"] += receipt["gross"]
                    expected_cash = previous_cash - receipt["gross"]
                else:
                    money["sale_gross"] += receipt["gross"]
                    money["tax"] += receipt["tax"]
                    money["basis_sold"] += event["basis_sold"]
                    expected_cash = previous_cash + receipt["net"]
            near(event["cash_after"], expected_cash, (expected_day, "player cash"))
            assert event["cash_after"] >= 0
            previous_cash = event["cash_after"]
        assert day["cargo"] == dict(+cargo)
        assert sum(sizes[pid] * qty for pid, qty in (+cargo).items()) <= header["cap"]
        near(previous_cash, day["cash"], (expected_day, "daily cash"))
        if day["arrived"]:
            assert previous_move and previous_move["arrives"] == expected_day
            assert previous_move["dest"] == day["position"] and not day["destination"]
            counts["arrivals"] += 1
            position = day["position"]
            cities.add(position)
            previous_move = None
        else:
            assert day["position"] == position
        if expected_day in (149, 179, 209, 239, 359, 479):
            last_cash[expected_day] = day["cash"]
        if header["level"] == "core":
            for pid in previous_mass.keys() | day["mass"].keys() | day["flows"].keys():
                flow = day["flows"].get(pid, {})
                expected = math.fsum([previous_mass.get(pid, 0)]
                    + [flow.get(key, 0) for key in POSITIVE]
                    + [-flow.get(key, 0) for key in NEGATIVE])
                actual = day["mass"].get(pid, 0)
                near(actual, expected, (expected_day, pid, "world mass"))
                assert actual >= 0
                biggest_residual = max(biggest_residual, abs(actual - expected))
        previous_mass = day["mass"]
        if header["level"] == "core":
            counts["npc_deliveries"] += len(day["deliveries"])
    assert previous_move is None
    lot_value = keys_total(footer["cost_basis"])
    near(money["purchases"], money["basis_sold"] + lot_value, "cost basis")
    near(previous_cash, 500 + money["sale_gross"] - money["tax"] - money["purchases"] - money["travel"],
         "cash identity")
    if header["run"] == "play":
        assert counts["buy"] > 0 and counts["sell"] > 0 and counts["arrivals"] > 0
    return {"days": len(days), "counts": counts, "money": money, "cash": previous_cash,
            "unsold": dict(+cargo), "unsold_cost": lot_value, "rejects": rejects,
            "top_opportunities": opportunities.most_common(8), "max_mass_residual": biggest_residual if header["level"] == "core" else None,
            "rng": footer["rng"], "end_digest": days[-1]["digest"], "cities": sorted(cities),
            "cash_checkpoints": last_cash, "min_cash": min(day["cash"] for day in days),
            "arrival_info_age_range": [min(ages), max(ages)] if ages else None,
            "net_after_sold_basis_and_travel": money["sale_gross"] - money["tax"] - money["basis_sold"] - money["travel"]}


def arrival_outcomes(days):
    """Compare observed opportunities with outcomes at their actual arrival cities."""
    frames = {row["day"]: row for row in days}
    actions = {row["day"] - 1: row["actions"] for row in days}
    outcomes = Counter()
    examples = []
    matched_deliveries = 0
    for daily_actions in actions.values():
        for pick in (action for action in daily_actions if action["kind"] == "opportunity"):
            arrivals = actions.get(pick["arrives"], [])
            sale = next((action for action in arrivals if action["kind"] == "sell"
                         and action["pid"] == pick["pid"] and action["city"] == pick["dest"]), None)
            rejected = next((action for action in arrivals if action["kind"] == "rejected_sell"
                             and action["pid"] == pick["pid"] and action["city"] == pick["dest"]), None)
            delivered = sum(qty for day in range(pick["day"] + 1, pick["arrives"] + 1)
                            for city, pid, qty in frames[day]["deliveries"]
                            if city == pick["dest"] and pid == pick["pid"])
            matched_deliveries += bool(delivered)
            sold = sale["qty"] if sale else 0
            if sold == pick["qty"]:
                result = "full"
            elif sold:
                result = "partial"
            elif rejected:
                result = "refused"
            else:
                result = "unobserved"
            outcomes[result] += 1
            if len(examples) < 5:
                examples.append({**pick, "sold_on_arrival": sold, "result": result,
                                 "matching_carrier_units": delivered,
                                 "reason": rejected["reason"] if rejected else None})
    return {"counts": outcomes, "with_matching_carrier_delivery": matched_deliveries, "examples": examples}


def compare(left, right):
    left_start, left_days, left_end = left
    right_start, right_days, right_end = right
    assert left_start["initial"] == right_start["initial"]
    assert left_start["geography_sha256"] == right_start["geography_sha256"]
    assert len(left_days) == len(right_days)
    for a, b in zip(left_days, right_days):
        for field in ("day", "digest", "core_digest"):
            assert a[field] == b[field], (field, a["day"], a[field], b[field])
        if "actions" in a and "actions" in b:
            assert a["actions"] == b["actions"]
    assert left_end["final"] == right_end["final"]
    assert left_end["rng"] == right_end["rng"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("verify", "compare", "legacy"))
    parser.add_argument("runs", type=Path, nargs="+")
    options = parser.parse_args()
    if options.mode == "legacy":
        runs = []
        for path in options.runs:
            data = json.loads(path.read_text(encoding="utf-8"))
            for field in ("elapsed_usec", "step_usec", "save_action"):
                data.pop(field, None)
            assert data["complete"] and data["days"] == 120 and len(data["rows"]) == 121
            runs.append(data)
        assert all(data == runs[0] for data in runs)
        print("legacy identical", len(runs), "rng", runs[0]["rng"])
    else:
        runs = [read(path) for path in options.runs]
        if options.mode == "compare":
            assert len(runs) >= 2
            for run in runs[1:]:
                compare(runs[0], run)
            print("equal initial, daily core and land, final and RNG", len(runs), "runs", runs[0][2]["rng"])
        else:
            for path, run in zip(options.runs, runs):
                summary = verify(*run)
                with path.open("rb") as file:
                    summary["sha256"] = hashlib.file_digest(file, "sha256").hexdigest()
                if run[0]["level"] == "core" and run[0]["run"] == "play":
                    summary["on_arrival"] = arrival_outcomes(run[1])
                summary["source_sha"] = run[0]["source_sha"]
                summary["geography_sha256"] = run[0]["geography_sha256"]
                summary["master_sha256"] = run[0]["master_sha256"]
                summary["elapsed_seconds"] = run[2]["elapsed_usec"] / 1e6
                print(json.dumps(summary, ensure_ascii=False, sort_keys=True))


if __name__ == "__main__":
    main()
