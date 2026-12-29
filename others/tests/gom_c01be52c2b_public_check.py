"""Independently reconcile and summarize scheme 9 public spending traces."""

import argparse
import csv
import json
from collections import Counter, defaultdict
from decimal import Decimal
from itertools import groupby
from pathlib import Path
from time import perf_counter

from gom_c01be52b_finance_check import account, final_day, read
from gom_c01be52c1_private_check import equal, num, reconcile

ZERO = Decimal(0)
CATEGORIES = ("public_admin", "public_maintenance", "public_discretionary")


def verify_spending(folder, settings):
    actual = defaultdict(lambda: ZERO)
    for row in read(folder, "finance_transactions"):
        kind = row["reason"]
        if kind not in CATEGORIES:
            continue
        city = row["from_id"]
        assert row["kind"] == "actual" and row["to_id"] == city
        assert account(row, "from_") == ("city_public", city, "funds")
        assert account(row, "to_") == ("city_private", city, "")
        actual[final_day(row), city, kind] += num(row, "amount")

    cycles = defaultdict(list)
    rows = read(folder, "finance_public_spending_daily")
    for (day, city), records in groupby(rows, lambda r: (int(r["day"]), r["city_id"])):
        assert (day, city) not in cycles and day % int(settings["period"]) == 0
        ordered = [CATEGORIES[0]]
        if settings["mode"] in {"maintenance", "extended"}:
            ordered.append(CATEGORIES[1])
        if settings["mode"] == "extended":
            ordered.append(CATEGORIES[2])
        entries = list(records)
        if all(row["status"] == "rejected" for row in entries):
            for row in entries:
                assert num(row, "paid") == 0 and row["unpaid"] == ""
            cycles[day, city] = entries
            continue
        assert [r["kind"] for r in entries] == ordered
        funds = num(entries[0], "funds_before")
        private = num(entries[0], "private_before")
        coefficient = {k: Decimal(str(v)) for k, v in settings.items() if k != "mode"}
        for row in entries:
            kind = row["kind"]
            rank = num(row, "rank")
            reserve = rank * coefficient["reserve_per_rank"]
            if kind == CATEGORIES[0]:
                quoted = rank * coefficient["admin_per_rank"]
            elif kind == CATEGORIES[1]:
                quoted = (num(row, "road_degree") * coefficient["road_per_neighbor"]
                          + num(row, "port_level") * coefficient["port_per_level"])
            else:
                quoted = min(coefficient["extra_cap"],
                             max(ZERO, funds - reserve) * coefficient["extra_rate"])
            paid = min(quoted, max(ZERO, funds))
            equal(num(row, "funds_before"), funds)
            equal(num(row, "private_before"), private)
            equal(num(row, "reserve_target"), reserve)
            equal(num(row, "quoted"), quoted)
            equal(num(row, "paid"), paid)
            equal(num(row, "unpaid"), quoted - paid)
            equal(actual.pop((day, city, kind), ZERO), paid)
            funds -= paid
            private += paid
            equal(num(row, "funds_after"), funds)
            equal(num(row, "private_after"), private)
        cycles[day, city] = entries
    assert not actual

    for row in read(folder, "city_accounts_daily"):
        day = int(row["day"])
        key = (day, row["city_id"])
        expected_cycle = settings["mode"] != "off" and day % int(settings["period"]) == 0
        assert (key in cycles) == expected_cycle
        by_kind = {r["kind"]: num(r, "paid") for r in cycles.get(key, [])}
        for kind in CATEGORIES:
            equal(num(row, kind), by_kind.get(kind, ZERO))
        income = sum(num(row, x) for x in ("npc_sale_tax", "player_sale_tax", "travel_income", "escort_income",
                                         "other_actual_in"))
        expenses = sum(num(row, x) for x in ("commission_reserved", "other_actual_out", *CATEGORIES))
        equal(num(row, "closing_funds") - num(row, "opening_funds"), income - expenses)
    return cycles


def total(rows, field):
    return sum(num(r, field) for r in rows if r[field] != "")


def category_stats(rows):
    results = {}
    for kind in CATEGORIES:
        group = [r for r in rows if r["kind"] == kind]
        for field in ("quoted", "paid", "unpaid"):
            results[kind + "_" + field] = total(group, field)
        quote = results[kind + "_quoted"]
        results[kind + "_paid_fraction"] = results[kind + "_paid"] / quote if quote else ""
    return results


def window(account_rows, endpoint, horizon, length):
    target = endpoint - min(horizon, length) + 1
    return num(account_rows[endpoint], "closing") - num(account_rows[target], "opening")


def summarize(folder):
    start = perf_counter()
    meta = json.loads((folder / "session.txt").read_text())
    assert meta["schema_version"] == 9 and meta["end_reason"] == "stopped"
    world, private, _, _, _, *errors = reconcile(folder)
    cycles = verify_spending(folder, {**meta["public_spending"], "mode":meta["effective_public_spending"]})
    dates = sorted(world)
    horizons = sorted({120, 360, 720, len(dates)})
    horizon_dates = {dates[h - 1] for h in horizons if h <= len(dates)}
    measured = {"external":meta["external_trade_mode"], "npc_mode":meta["effective_npc_recirculation"],
                "public_mode":meta["effective_public_spending"]}
    accounts = defaultdict(dict)
    for row in read(folder, "finance_accounts_daily"):
        if row["type"] in {"npc", "city_public", "city_private"}:
            accounts[account(row)][int(row["day"])] = row
    sales = list(read(folder, "npc_trades"))
    delivery = list(read(folder, "npc_deliveries"))
    roles = {r["npc_id"]:r["role"] for r in read(folder, "npc_daily")}
    markets = [r for r in read(folder, "city_daily") if int(r["day"]) in horizon_dates]
    industry = defaultdict(list)
    for row in read(folder, "industry_daily"):
        industry[int(row["day"])].append(num(row, "utilization"))
    npc_payments = list(read(folder, "finance_npc_recirculation_daily"))
    wool = {(int(r["day"]), r["city_id"]):r["closing_mid"]
        for r in read(folder, "city_product_flows_daily") if int(r["day"]) in horizon_dates
        and r["pid"] == "PR002" and r["city_id"] in {"RE0003", "RE0004"}}
    out = {"comparison":[], "city_summary":[], "npc_summary":[]}
    for h in horizons:
        if h > len(dates):
            continue
        endpoint = dates[h - 1]
        x = {**measured, "days":h}
        period = {(d,c):r for (d,c),r in cycles.items() if d <= endpoint}
        entries = [r for rows in period.values() for r in rows]
        accepted = [r for r in entries if r["status"] != "rejected"]
        by_role = Counter()
        for key in accounts:
            if key[0] == "npc":
                by_role[roles[key[1]]] += num(accounts[key][endpoint], "closing")
        final = world[endpoint]
        x.update({key:num(final, key) for key in ("closing", "funds", "treasury", "private_position",
                                                 "private_debt", "cash_equivalent", "npc")})
        x["profit_cash_fraction"] = by_role["profit"] / x["npc"] if x["npc"] else ""
        x["public_to_private"] = total(accepted, "paid")
        x["public_unpaid"] = total(accepted, "unpaid")
        x["external_net"] = sum(num(world[d], "external_in") - num(world[d], "external_out")
                                for d in dates[:h])
        x["commission_arrivals"] = sum(r["phase"] == "arrive" and int(r["day"]) <= endpoint for r in delivery)
        x["profit_arrivals"] = sum(r["role"] == "profit" and r["phase"] == "arrive" and int(r["day"]) <= endpoint for r in sales)
        x["market_buyable_varieties_sum"] = sum(int(r["buyable_count"]) for r in markets if int(r["day"]) == endpoint)
        activity = [util for d in dates[:h] for util in industry[d]]
        x["workshop_utilization"] = sum(activity)/len(activity)
        x["pilton_highmoor_wool_mid_gap"] = Decimal(wool[endpoint,"RE0003"]) - Decimal(wool[endpoint,"RE0004"])
        cities = [ref[1] for ref in accounts if ref[0] == "city_private"]
        x["zero_funds_end"] = sum(num(accounts["city_public", city, "funds"][endpoint], "closing") <= 0 for city in cities)
        arrivals = [r for r in npc_payments if r["kind"] == "commission_arrival" and int(r["day"]) <= endpoint]
        x["commission_net_quote"] = total(arrivals, "net_quote")
        x["commission_net_paid"] = total(arrivals, "net_paid")
        x["commission_quote_losses"] = sum(bool(r["net_quote"]) and num(r, "net_quote") < ZERO for r in arrivals)
        x["empty_travel_paid"] = total([r for r in npc_payments if r["kind"] == "empty"
                                       and int(r["day"]) <= endpoint], "paid")
        out["comparison"].append(x)
        for city in cities:
            recent = [rows for (d,c),rows in period.items() if c == city]
            rows = [r for group in recent for r in group if r["status"] != "rejected"]
            misses = [int(group[0]["day"]) for group in recent if any(r["status"] == "shortage" for r in group)]
            streak = maximum = 0
            for group in recent:
                if any(r["status"] == "shortage" for r in group):
                    streak += 1
                    maximum = max(maximum,streak)
                elif not all(r["status"] == "rejected" for r in group):
                    streak = 0
            result = {**measured, "days":h, "city_id":city, "shortage_cycles":len(misses),
                      "first_shortage_day":min(misses) if misses else "", "max_shortage_streak_cycles":maximum,
                      "closing_shortage_streak_cycles":streak,
                      "rejected_cycles":sum(all(r["status"] == "rejected" for r in group) for group in recent),
                      "private_debt":num(private[endpoint,city], "diagnostic_debt"), **category_stats(rows)}
            for kind, ref in [("funds", ("city_public",city,"funds")), ("treasury", ("city_public",city,"treasury")),
                              ("private", ("city_private",city,""))]:
                series = accounts[ref]
                result.update({kind+"_closing":num(series[endpoint], "closing"),
                    kind+"_min_day_end":min(num(series[d],"closing") for d in dates[:h]),
                    kind+"_net7":window(series,endpoint,h,7), kind+"_net30":window(series,endpoint,h,30)})
            out["city_summary"].append(result)
        for key, series in accounts.items():
            if key[0] == "npc":
                rows = [r for r in npc_payments if r["npc_id"] == key[1] and int(r["day"]) <= endpoint]
                out["npc_summary"].append({**measured, "days":h, "npc_id":key[1], "role":roles[key[1]],
                    "cash":num(series[endpoint],"closing"), "net7":window(series,endpoint,h,7),
                    "net30":window(series,endpoint,h,30), "npc_recirculation_paid":total(rows,"paid"),
                    "npc_recirculation_waived":total(rows,"waived"), "commission_net_quote":total(rows,"net_quote"),
                    "commission_net_paid":total(rows,"net_paid")})
    out["verification"] = {**measured, "account_error":str(errors[0]), "world_error":str(errors[1]),
                           "product_error":str(errors[2]), "seconds":round(perf_counter()-start,3),
                           "trace_bytes":sum(p.stat().st_size for p in folder.iterdir() if p.is_file())}
    return out


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("trace", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--seed", type=int, default=40401)
    args = parser.parse_args()
    data = summarize(args.trace)
    args.output.mkdir(parents=True,exist_ok=True)
    for key, rows in data.items():
        if key == "verification":
            (args.output / (key + ".json")).write_text(json.dumps({"seed":args.seed, **rows}))
        elif rows:
            with (args.output / (key + ".csv")).open("w",newline="",encoding="utf-8") as stream:
                writer = csv.DictWriter(stream, ["seed", *rows[0]])
                writer.writeheader()
                for row in rows:
                    writer.writerow({"seed":args.seed, **row})
