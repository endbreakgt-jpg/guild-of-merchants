"""Independently replay finance CSVs and print the 120/360-day comparisons."""

import argparse
import csv
from collections import defaultdict
from decimal import Decimal
from itertools import groupby
from pathlib import Path

ZERO = Decimal(0)
EPSILON = Decimal("0.000001")
MANAGED = {"player", "npc", "city_public", "escrow"}


def read(folder, name):
    with (folder / (name + ".csv")).open(encoding="utf-8", newline="") as stream:
        yield from csv.DictReader(stream)


def account(row, prefix=""):
    return tuple(row[prefix + field] for field in ("type", "id", "subaccount"))


def final_day(row):
    return int(row["day"]) + int(row["phase"] == "between_days")


def close(actual, expected):
    assert abs(actual - expected) <= EPSILON, (actual, expected)


def check(folder, show_detail):
    actual = defaultdict(lambda: [ZERO, ZERO])
    boundaries = defaultdict(lambda: [ZERO, ZERO])
    reasons = defaultdict(lambda: [ZERO, ZERO, 0])
    sums_by_reason = defaultdict(lambda: [ZERO, 0])
    min_funds = {}
    minima = {}
    city_daily = {(int(row["day"]), row["city_id"]): row for row in read(folder, "city_accounts_daily")}
    for row in read(folder, "finance_transactions"):
        day, amount = final_day(row), Decimal(row["amount"])
        sums_by_reason[day, row["reason"]][0] += amount
        sums_by_reason[day, row["reason"]][1] += 1
        if row["kind"] not in {"actual", "boundary"}:
            continue
        payer, payee = account(row, "from_"), account(row, "to_")
        if payer[0] in MANAGED:
            actual[day, payer][1] += amount
        else:
            boundaries[day][0] += amount
            reasons[day, row["reason"]][0] += amount
        if payee[0] in MANAGED:
            actual[day, payee][0] += amount
        else:
            boundaries[day][1] += amount
            reasons[day, row["reason"]][1] += amount
        reasons[day, row["reason"]][2] += 1

    totals = defaultdict(lambda: [ZERO, ZERO])
    previous = {}
    max_account = ZERO
    snapshots = {}
    for day, entries in groupby(read(folder, "finance_accounts_daily"), lambda row: int(row["day"])):
        today = {}
        for row in entries:
            ref = account(row)
            income, cost = actual.pop((day, ref), [ZERO, ZERO])
            op, end, adj = (Decimal(row[field]) for field in ("opening", "closing", "adjustment"))
            if previous:
                close(op, previous.get(ref, ZERO))
            close(income, Decimal(row["in"]))
            close(cost, Decimal(row["out"]))
            max_account = max(max_account, abs(end - op - income + cost - adj))
            close(end - op, income - cost + adj)
            if ref[0] == "city_public":
                for when, val in (("opening", op), ("closing", end)):
                    close(val, Decimal(city_daily[day, ref[1]][when + "_" + ref[2]]))
            if ref[2] == "funds":
                minimum = Decimal(row["min_intraday"])
                min_funds[ref[1]] = min(minimum, min_funds.get(ref[1], minimum))
            totals[day][0] += op
            totals[day][1] += end
            today[ref] = end
        assert all(value == ZERO or key in today for key, value in previous.items())
        previous = today
        snapshots[day] = today
        minima[day] = min_funds.copy()

    world = list(read(folder, "finance_world_daily"))
    max_world = ZERO
    for row in world:
        day = int(row["day"])
        op, end = totals[day]
        income, cost = boundaries[day]
        close(op, Decimal(row["opening"]))
        close(end, Decimal(row["closing"]))
        close(income, Decimal(row["boundary_in"]))
        close(cost, Decimal(row["boundary_out"]))
        residual = end - op - income + cost - Decimal(row["adjustment"])
        close(residual, ZERO)
        max_world = max(max_world, abs(residual))
    assert all(day > int(world[-1]["day"]) for day, _ in actual)

    v_balances = defaultdict(lambda: ZERO)
    private_min = defaultdict(lambda: ZERO)
    daily_min = defaultdict(lambda: ZERO)
    date_min = defaultdict(lambda: ZERO)
    v_flow = defaultdict(lambda: [ZERO, ZERO])
    v_snapshots = {}
    shadow_rows = read(folder, "finance_shadow_transactions")
    for (day, scenario, _), entries in groupby(
        shadow_rows, lambda row: (final_day(row), row["scenario"], row["transaction_id"])
    ):
        change = defaultdict(lambda: ZERO)
        for row in entries:
            if row["status"] != "committed":
                continue
            amount = Decimal(row["amount"])
            payer, payee = account(row, "from_"), account(row, "to_")
            change[payer] -= amount
            change[payee] += amount
            v_flow[day, scenario, payer][1] += amount
            v_flow[day, scenario, payee][0] += amount
        for ref, amount in change.items():
            key = scenario, ref
            daily_key = (day, scenario, ref)
            prior = v_balances[key]
            v_balances[key] += amount
            date_min[daily_key] = min(date_min.get(daily_key, prior), v_balances[key])
    previous_virtual = defaultdict(lambda: ZERO)
    max_shadow = ZERO
    for day, entries in groupby(read(folder, "finance_shadow_daily"), lambda row: int(row["day"])):
        v_snapshots[day] = {}
        for row in entries:
            scenario, ref = row["scenario"], account(row)
            key = scenario, ref
            income, cost = v_flow.pop((day, scenario, ref), [ZERO, ZERO])
            start = previous_virtual[key]
            end = start + income - cost
            low = min(start, date_min.get((day, scenario, ref), start))
            private_min[key] = min(private_min[key], low)
            daily_min[key] = min(daily_min[key], end)
            for computed, column in [(start, "opening"), (end, "closing"), (low, "min_intraday"),
                                     (income, "in"), (cost, "out"), (-private_min[key], "required_initial"),
                                     (-daily_min[key], "required_initial_day_end")]:
                close(computed, Decimal(row[column]))
            max_shadow = max(max_shadow, abs(end - Decimal(row["closing"])))
            previous_virtual[key] = end
            v_snapshots[day][key] = (end, -private_min[key], -daily_min[key])
    for day, values in v_snapshots.items():
        for scenario in ("V1", "V2"):
            close(sum(balance for (sc, _), (balance, _, _) in values.items() if sc == scenario), ZERO)
    assert all(day > int(world[-1]["day"]) for day, _, _ in v_flow)
    existing_product_residual = max(abs(Decimal(row["residual"])) for row in read(folder, "product_balance_daily"))
    print(f"{folder.name}: max errors account={max_account} world={max_world} shadow={max_shadow}"
          f" product={existing_product_residual}")

    for horizon in sorted({len(world), min(120, len(world))}):
        endpoint = world[horizon - 1]
        day = int(endpoint["day"])
        print("period", horizon, "opening", world[0]["opening"], "closing", endpoint["closing"],
              "in", sum(Decimal(row["boundary_in"]) for row in world[:horizon]),
              "out", sum(Decimal(row["boundary_out"]) for row in world[:horizon]))
        for field in ["player", "npc", "funds", "treasury", "escrow"]:
            print(field, endpoint[field])
        for scenario in ("V1", "V2"):
            cities = {ref[1]: value for (name, ref), value in v_snapshots[day].items()
                      if name == scenario and ref[0] == "city_private"}
            print(scenario, "total_net", round(sum(row[0] for row in cities.values()), 3),
                  "required_sum", round(sum(row[1] for row in cities.values()), 3),
                  "required_max", max(cities.items(), key=lambda item: item[1][1]))
        if not show_detail:
            continue
        for reason in sorted({reason for _, reason in reasons}):
            values = [row for (date, name), row in reasons.items() if date <= day and name == reason]
            amounts = [row[0] for (date, name), row in sums_by_reason.items() if date <= day and name == reason]
            print("reason", reason, round(sum(amounts), 6), *(round(sum(x[i] for x in values), 6) for i in range(3)))
        for reason in sorted({reason for _, reason in sums_by_reason}.difference({reason for _, reason in reasons})):
            values = [row for (date, name), row in sums_by_reason.items() if date <= day and name == reason]
            if values:
                print("reference", reason, round(sum(x[0] for x in values), 6), sum(x[1] for x in values))
        for ref, balance in snapshots[day].items():
            if ref[0] == "npc":
                print("npc", ref[1], round(balance, 6))
            if ref[2] == "funds":
                v1 = v_snapshots[day]["V1", ("city_private", ref[1], "")]
                v2 = v_snapshots[day]["V2", ("city_private", ref[1], "")]
                print("city", ref[1], round(balance, 3), round(minima[day][ref[1]], 3),
                      *(round(value, 3) for value in (*v1, *v2)))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("folders", nargs="+", type=Path)
    parser.add_argument("--detail", action="store_true")
    args = parser.parse_args()
    for folder in args.folders:
        check(folder, args.detail)


if __name__ == "__main__":
    main()
