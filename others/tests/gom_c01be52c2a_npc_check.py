"""Reconcile schema 8 recirculation with cash legs and existing product balances."""

import argparse
from collections import Counter, defaultdict
from decimal import Decimal
from pathlib import Path

from gom_c01be52b_finance_check import account, final_day, read
from gom_c01be52c1_private_check import equal, num, reconcile

ZERO = Decimal(0)
SERVICE = {"npc_stay_service", "npc_extra_service"}
TRAVEL = {"commission", "empty"}


def summarize(folder, detail):
    world, private, _, _, _, *errors = reconcile(folder)
    print("max_residual account/world/product", *errors)
    payments = list(read(folder, "finance_npc_recirculation_daily"))
    cash = list(read(folder, "finance_accounts_daily"))
    departures = {}
    arrivals = set()
    actual = defaultdict(lambda: [ZERO, ZERO])
    old_travel = defaultdict(lambda: ZERO)
    for row in read(folder, "finance_transactions"):
        reason = row["reason"]
        if reason.startswith("npc_travel_") and row["kind"] == "actual":
            old_travel[final_day(row), row["from_id"]] += num(row, "amount")
        if reason not in SERVICE and not reason.startswith("carrier_travel_"):
            continue
        assert row["kind"] == "actual" and row["from_type"] == "npc"
        assert row["to_type"] in {"city_private", "city_public"}
        key = (final_day(row), row["from_id"], row["related_id"] or reason)
        actual[key][int(row["to_type"] == "city_public")] += num(row, "amount")
    seen_services = set()
    for row in payments:
        kind, status = row["kind"], row["status"]
        if kind == "commission_arrival":
            job = row["job_id"]
            assert job not in arrivals
            arrivals.add(job)
            if job in departures:
                quote, paid = departures[job]
                equal(num(row, "net_quote"), num(row, "reward") - quote)
                equal(num(row, "net_paid"), num(row, "reward") - paid)
            continue
        quote, paid, waived = (num(row, key) for key in ("quoted_cost", "paid", "waived"))
        if kind in TRAVEL:
            assert row["role"] == "logistics" and row["job_id"] not in departures
            departures[row["job_id"]] = quote, paid
        if status == "reference_only":
            assert paid == waived == ZERO
            continue
        assert status == "settled"
        key = (int(row["day"]), row["npc_id"], row["job_id"] or kind)
        if kind in SERVICE:
            assert key not in seen_services
            seen_services.add(key)
        private_paid, public_paid = actual.pop(key, [ZERO, ZERO])
        equal(private_paid, num(row, "private_paid"))
        equal(public_paid, num(row, "public_paid"))
        equal(private_paid + public_paid, paid)
        equal(quote, paid + waived)
        before = num(row, "cash_before")
        equal(paid, min(quote, max(before, ZERO)))
        equal(num(row, "cash_after"), before - paid)
    assert not actual

    dates = sorted(world)
    markets = list(read(folder, "city_daily"))
    industries = list(read(folder, "industry_daily"))
    npcs = list(read(folder, "npc_daily"))
    trades = list(read(folder, "npc_trades"))
    rejections = [r for r in read(folder, "npc_rejections") if r["reason"] == "NO_CASH"]
    horizons = sorted({120, 360, 720, len(dates)})
    checkpoints = {dates[h - 1] for h in horizons if h <= len(dates)}
    quotes = [r for r in read(folder, "city_product_flows_daily")
              if int(r["day"]) in checkpoints and r["pid"] == "PR002"
              and r["city_id"] in {"RE0003", "RE0004"}] if detail else []
    for horizon in horizons:
        if len(dates) < horizon:
            continue
        endpoint = dates[horizon - 1]
        period_rows = [r for r in payments if int(r["day"]) <= endpoint]
        completed = [r for r in period_rows if r["kind"] == "commission_arrival" and r["net_quote"]]
        settled = [r for r in period_rows if r["status"] == "settled"]
        now = world[endpoint]
        by_role = defaultdict(lambda: ZERO)
        for npc in npcs:
            if int(npc["day"]) == endpoint:
                by_role[npc["role"]] += num(npc, "cash")
        affected = [r for (day, _), r in private.items() if day == endpoint and r["first_debt_day"]]
        print("days", horizon, *(f"{key}={num(now, key):.3f}" for key in
              ("closing", "cash_equivalent", "private_position", "private_debt", "funds", "npc",
               "goods_escrow", "reward_escrow")))
        for kind in ("commission", "empty", "npc_stay_service", "npc_extra_service"):
            rows = [r for r in period_rows if r["kind"] == kind]
            print("cost", kind, len(rows), *(f"{key}={sum(num(r,key) for r in rows):.6f}" for key
                  in ("quoted_cost", "paid", "waived")), "shortages", sum(num(r,"waived") > ZERO for r in rows))
        print("reflow", *(f"{key}={sum(num(r,key) for r in settled):.3f}"
              for key in ("private_paid", "public_paid")))
        print("commission_returns", len(completed), *(f"{key}={sum(num(r,key) for r in completed):.3f}"
              for key in ("reward", "net_quote", "net_paid")),
              "quote_losses", sum(num(r,"net_quote") < 0 for r in completed),
              "paid_losses", sum(num(r,"net_paid") < 0 for r in completed))
        npc_total = num(now, "npc")
        profit_share = 100 * by_role["profit"] / npc_total if npc_total else ZERO
        print("npc", *(f"{role}={total:.3f}" for role, total in sorted(by_role.items())),
              f"profit_share_pct={profit_share:.3f}",
              "profit_arrivals", sum(r["phase"] == "arrive" and r["role"] == "profit"
                                     and int(r["day"]) <= endpoint for r in trades),
              "profit_no_cash_candidates", sum(int(r["count"]) for r in rejections
                                                 if r["role"] == "profit" and int(r["day"]) <= endpoint),
              "profit_idle_zero_cash_days", sum(r["role"] == "profit" and r["enroute"] == "false"
                                               and num(r, "cash") <= ZERO and int(r["day"]) <= endpoint for r in npcs),
              f"existing_npc_travel={sum(q for (d, _), q in old_travel.items() if d <= endpoint):.3f}")
        activity = [num(r, "utilization") for r in industries if int(r["day"]) <= endpoint]
        end_markets = [r for r in markets if int(r["day"]) == endpoint]
        print("economy", f"workshop_pct={100 * sum(activity) / len(activity):.3f}",
              f"buyable_all={sum(int(r['buyable_count']) for r in end_markets)}",
              f"external_net={sum(num(world[d],'external_in')-num(world[d],'external_out') for d in dates[:horizon]):.3f}",
              "cities_ever_in_debt", len(affected))
        if not detail:
            continue
        week_start = max(dates[0], endpoint - 6)
        month_start = max(dates[0], endpoint - 29)
        print("window_days", endpoint - week_start + 1, endpoint - month_start + 1)
        account_rows = [r for r in cash if int(r["day"]) in {endpoint, week_start, month_start}]
        openings = {(int(r["day"]), account(r)): num(r, "opening") for r in account_rows}
        npc_ends = {r["npc_id"]: r for r in npcs if int(r["day"]) == endpoint}
        idle = Counter(r["npc_id"] for r in npcs if endpoint - 30 < int(r["day"]) <= endpoint
                       and r["role"] == "profit" and Decimal(r["cash"]) <= ZERO and r["enroute"] == "false")
        for r in account_rows:
            if int(r["day"]) != endpoint or r["type"] not in {"city_private", "city_public", "npc"}:
                continue
            ref = account(r)
            end = num(r, "closing")
            low = min(num(x, "min_intraday") for x in cash if int(x["day"]) <= endpoint and account(x) == ref)
            print("account", *ref, f"close={end:.3f}", f"min={low:.3f}",
                  f"net7={end-openings[week_start,ref]:.3f}", f"net30={end-openings[month_start,ref]:.3f}")
            if r["type"] == "city_private":
                p = private[endpoint, r["id"]]
                days_in_debt = sum(num(row, "diagnostic_debt") > ZERO for (d,c), row in private.items()
                                   if c == r["id"] and d <= endpoint)
                print("debt", r["id"], p["first_debt_day"] or "-", p["max_debt"], days_in_debt)
            if r["type"] == "npc":
                npc = npc_ends[r["id"]]
                own = [x for x in settled if x["npc_id"] == r["id"]]
                out = sum(num(x,"paid") for x in own)
                waived = sum(num(x,"waived") for x in own)
                existing = sum(q for (d, npc_id), q in old_travel.items() if d <= endpoint and npc_id == r["id"])
                print("npc_cost", r["id"], npc["role"], f"paid={out:.3f}", f"waived={waived:.3f}",
                      f"existing_travel={existing:.3f}",
                      "first_shortage", next((x["day"] for x in own if num(x,"waived") > ZERO), "-"),
                      "idle_no_cash_last30", idle[r["id"]])
        sheep = {r["city_id"]: r["closing_mid"] for r in quotes if int(r["day"]) == endpoint
                 and r["pid"] == "PR002" and r["city_id"] in {"RE0003", "RE0004"}}
        if sheep.get("RE0003") and sheep.get("RE0004"):
            print("wool_mid_gap", f"{Decimal(sheep['RE0003']) - Decimal(sheep['RE0004']):.4f}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("folder", type=Path)
    parser.add_argument("--detail", action="store_true")
    args = parser.parse_args()
    summarize(args.folder, args.detail)
