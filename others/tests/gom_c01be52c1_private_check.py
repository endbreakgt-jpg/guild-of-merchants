"""Reconcile schema 7 cash and report 120/360-day economic checkpoints."""

import argparse
from collections import defaultdict
from decimal import Decimal
from itertools import groupby
from pathlib import Path

from gom_c01be52b_finance_check import account, final_day, read

ZERO = Decimal(0)
MANAGED = {"player", "npc", "city_public", "city_private", "escrow"}
EPSILON = Decimal("0.000001")


def equal(computed, expected):
    assert abs(computed - expected) <= EPSILON, (computed, expected)


def num(row, column):
    return Decimal(row[column])


def add_leg(net, row, amount):
    payer, payee = account(row, "from_"), account(row, "to_")
    net[payer] -= amount
    net[payee] += amount
    return payer, payee


def reconcile(folder):
    legs = defaultdict(lambda: [ZERO, ZERO])
    boundary = defaultdict(lambda: [ZERO, ZERO, ZERO, ZERO])
    reasons = defaultdict(lambda: ZERO)
    city_reasons = defaultdict(lambda: ZERO)
    minima = {}
    positions = {}
    txs = read(folder, "finance_transactions")
    for (day, _), rows in groupby(txs, lambda r: (final_day(r), r["transaction_id"])):
        delta = defaultdict(lambda: ZERO)
        for row in rows:
            if row["kind"] not in ("actual", "boundary"):
                continue
            amount = num(row, "amount")
            source, dest = add_leg(delta, row, amount)
            reasons[day, row["reason"]] += amount
            if source[0] in MANAGED:
                legs[day, source][1] += amount
            else:
                boundary[day][0] += amount
                if source[0] == "external":
                    boundary[day][2] += amount
            if dest[0] in MANAGED:
                legs[day, dest][0] += amount
            else:
                boundary[day][1] += amount
                if dest[0] == "external":
                    boundary[day][3] += amount
        for ref, amount in delta.items():
            if ref[0] == "city_private":
                prior = positions.get(ref, ZERO)
                positions[ref] = prior + amount
                minima[day, ref] = min(minima.get((day, ref), prior), positions[ref])
    # Group both directions of domestic transfers by private city and purpose.
    for row in read(folder, "finance_transactions"):
        if row["kind"] not in ("actual", "boundary"):
            continue
        for side, sign in [("from_", -1), ("to_", 1)]:
            ref = account(row, side)
            if ref[0] == "city_private":
                city_reasons[final_day(row), ref[1], row["reason"]] += sign * num(row, "amount")

    world = {int(row["day"]): row for row in read(folder, "finance_world_daily")}
    private = {(int(row["day"]), row["city_id"]): row for row in read(folder, "finance_private_daily")}
    previous = {}
    initial = {}
    persisted_min = {}
    first_debt = {}
    snapshot = {}
    max_account = ZERO
    max_world = ZERO
    for day, rows in groupby(read(folder, "finance_accounts_daily"), lambda r: int(r["day"])):
        start_total = ZERO
        current = {}
        for row in rows:
            ref = account(row)
            opening, closing, adjustment = (num(row, c) for c in ["opening", "closing", "adjustment"])
            income, expense = legs.pop((day, ref), [ZERO, ZERO])
            if previous:
                equal(opening, previous.get(ref, ZERO))
            initial.setdefault(ref, opening)
            equal(income, num(row, "in"))
            equal(expense, num(row, "out"))
            residual = closing - opening - income + expense - adjustment
            equal(residual, ZERO)
            max_account = max(max_account, abs(residual))
            current[ref] = closing
            start_total += opening
            if ref[0] != "city_private":
                continue
            city = ref[1]
            record = private[day, city]
            minimum = minima.get((day, ref), opening - initial[ref]) + initial[ref]
            persisted_min[city] = min(persisted_min.get(city, opening), minimum)
            if minimum < -EPSILON:
                first_debt.setdefault(city, day)
            equal(opening, num(record, "opening_position"))
            equal(closing, num(record, "closing_position"))
            equal(max(ZERO, closing), num(record, "cash_equivalent"))
            equal(max(ZERO, -closing), num(record, "diagnostic_debt"))
            equal(minimum, num(record, "min_intraday"))
            equal(max(ZERO, -persisted_min[city]), num(record, "max_debt"))
            if city in first_debt:
                assert int(record["first_debt_day"]) == first_debt[city]
        assert all(value == 0 or ref in current for ref, value in previous.items())
        previous = current
        row = world[day]
        inflow, outflow, external_in, external_out = boundary[day]
        closing = sum(current.values())
        residual = closing - start_total - inflow + outflow - num(row, "adjustment")
        equal(residual, ZERO)
        max_world = max(max_world, abs(residual))
        for value, column in (
            (closing, "closing"), (start_total, "opening"), (inflow, "boundary_in"),
            (outflow, "boundary_out"), (external_in, "external_in"), (external_out, "external_out"),
            (sum(max(ZERO, x) for x in current.values()), "cash_equivalent"),
            (sum(max(ZERO, -x) for ref, x in current.items() if ref[0] == "city_private"), "private_debt"),
            (sum(max(ZERO, -x) for ref, x in current.items() if ref[0] != "city_private"), "other_negative"),
            (sum(x for ref, x in current.items() if ref[0] == "city_private"), "private_position"),
            (sum(x for ref, x in current.items() if ref[0] == "escrow" and ref[2] == "goods"), "goods_escrow"),
            (sum(x for ref, x in current.items() if ref[0] == "escrow" and ref[2] not in ("goods", "storage")), "reward_escrow"),
        ):
            equal(value, num(row, column))
        if "storage_escrow" in row:
            equal(sum(x for ref, x in current.items() if ref[0] == "escrow" and ref[2] == "storage"), num(row, "storage_escrow"))
        if day in (min(world) + 119, min(world) + 359):
            snapshot[day] = current

    assert all(day > max(world) for day, _ in legs)
    holdings = ("market", "buffer", "npc", "player", "stall")
    inflows = ("base_produced", "industry_output", "debug_adjustment", "imported", "external_import",
               "random_supply", "emergency_supply", "other_external_in")
    outflows = ("market_consumed", "industry_input", "backlog_absorbed", "water_loss", "decay_loss",
                "contract_delivered", "stall_sold", "stall_expired", "travel_event_loss",
                "other_external_out", "external_export")
    product_error = ZERO
    for row in read(folder, "product_balance_daily"):
        stocks = holdings + (("warehouse",) if "opening_warehouse" in row else ())
        change = sum(num(row, "closing_" + item) - num(row, "opening_" + item) for item in stocks)
        net_flow = sum(num(row, item) for item in inflows) - sum(num(row, item) for item in outflows)
        equal(change - net_flow, num(row, "residual"))
        product_error = max(product_error, abs(change - net_flow))
    equal(product_error, ZERO)
    validate_shipments(folder, world, reasons)
    old_errors = {
        field: max(abs(num(r, field)) for r in read(folder, "city_accounts_daily"))
        for field in ("funds_residual", "treasury_residual", "escrow_residual")
    }
    for error in old_errors.values():
        equal(error, ZERO)
    return world, private, snapshot, reasons, city_reasons, max_account, max_world, product_error


def validate_shipments(folder, world, reasons):
    if not any(num(row, "private_position") or num(row, "private_debt") for row in world.values()):
        return
    for direction, field in (("import", "external_out"), ("export", "external_in")):
        total = sum(num(row, field) for row in world.values())
        expected = sum(amount for (_, reason), amount in reasons.items() if reason == "external_" + direction)
        equal(total, expected)
    quotes = {}
    totals = defaultdict(lambda: ZERO)
    for row in read(folder, "npc_deliveries"):
        if row["settlement_model"] != "commercial_v1":
            continue
        if row["phase"] == "depart":
            cost = num(row, "goods_reserved")
            equal(cost, num(row, "goods_unit_price") * num(row, "actual_qty"))
            quotes[row["delivery_id"]] = (cost, num(row, "reward_reserved"))
            totals["commission_goods_reserve"] += cost
            totals["commission_reward_reserve"] += num(row, "reward_reserved")
        if row["phase"] == "arrive":
            cost = num(row, "goods_paid")
            if row["delivery_id"] in quotes:
                quote, reward = quotes.pop(row["delivery_id"])
                equal(cost, quote)
                equal(num(row, "reward_paid"), reward)
            totals["commission_goods_pay"] += cost
            totals["commission_reward_pay"] += num(row, "reward_paid")
    for key, amount in totals.items():
        equal(amount, sum(q for (_, reason), q in reasons.items() if reason == key))


def show(folder, detail):
    world, private, snapshots, reasons, city_reasons, account_error, world_error, product_error = reconcile(folder)
    print("max_residual", "account", account_error, "world", world_error, "product", product_error)
    start = min(world)
    city_markets = list(read(folder, "city_daily"))
    industries = list(read(folder, "industry_daily"))
    deliveries = list(read(folder, "npc_deliveries"))
    npc_sales = list(read(folder, "npc_trades"))
    price_file = folder / "product_daily.csv"
    watched = {}
    if price_file.exists():
        for item in read(folder, "product_daily"):
            if int(item["day"]) in snapshots and item["pid"] in {"PR002", "PR032", "PR035"}:
                watched[int(item["day"]), item["city_id"], item["pid"]] = item
    for day, accounts in snapshots.items():
        row = world[day]
        fields = ("closing", "funds", "npc", "private_position", "private_debt", "cash_equivalent",
                  "goods_escrow", "reward_escrow")
        print("period", day - start + 1, *(f"{f}={num(row, f):.3f}" for f in fields))
        print("flows", *(f"{f}={sum(num(r, f) for d, r in world.items() if d <= day):.3f}"
                         for f in ("boundary_in", "boundary_out", "external_in", "external_out")))
        markets = {r["city_id"]: r for r in city_markets if int(r["day"]) == day}
        activity = [num(r, "utilization") for r in industries if int(r["day"]) <= day]
        sold = [num(r, "net_profit") for r in npc_sales if int(r["day"]) <= day and r["net_profit"]]
        print("market", f"workshop_pct={100 * sum(activity) / len(activity):.3f}",
              f"buyable_all={sum(int(r['buyable_count']) for r in markets.values())}",
              f"npc_trade_profit={sum(sold):.3f}",
              "commission_departures", sum(r["phase"] == "depart" and int(r["day"]) <= day for r in deliveries),
              "commission_deliveries", sum(r["phase"] == "arrive" and int(r["day"]) <= day for r in deliveries))
        profit_cash = sum(v for a, v in accounts.items() if a[0] == "npc" and a[1] in {"NPC02", "NPC04", "NPC06"})
        print("profit_npc", f"cash={profit_cash:.3f}", f"share_pct={100 * profit_cash / num(row, 'npc'):.3f}")
        debt = [r for (d, _), r in private.items() if d == day and r["first_debt_day"]]
        print("debt_cities", len(debt), "first", min((r["first_debt_day"] for r in debt), default="-"))
        for pid in ("PR002", "PR032", "PR035"):
            supply = watched.get((day, "RE0004", pid))
            sale = watched.get((day, "RE0003", pid))
            if supply and sale:
                print("gross_price_gap", pid, "Highmoor_to_Pilton", f"{num(sale, 'bid') - num(supply, 'ask'):.3f}",
                      "ask", supply["ask"], "bid", sale["bid"], "source_qty", supply["qty"])
        if not detail:
            continue
        for why in sorted({key for _, key in reasons}):
            total = sum(q for (d, key), q in reasons.items() if d <= day and key == why)
            print("reason", why, f"{total:.3f}")
        for city in markets:
            r = private.get((day, city), {})
            print("city", city, "buyable/qty", f"{markets[city]['buyable_count']}/{markets[city]['player_qty']}",
                  "funds", f"{accounts['city_public', city, 'funds']:.3f}",
                  *(f"{f}={r.get(f, '')}" for f in ("closing_position", "first_debt_day", "max_debt")))
            if city in {"RE0003", "RE0004", "RE0020"} and r:
                for why in sorted({reason for d, c, reason in city_reasons if c == city and d <= day}):
                    total = sum(x for (d, c, reason), x in city_reasons.items() if d <= day and c == city and reason == why)
                    print("city_flow", city, why, f"{total:.3f}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("folder", type=Path)
    parser.add_argument("--detail", action="store_true")
    args = parser.parse_args()
    show(args.folder, args.detail)
