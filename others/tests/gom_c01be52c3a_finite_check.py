"""Reconcile schema 11 and aggregate finite-finance limits at each checkpoint."""

import argparse
import json
from collections import Counter, defaultdict
from decimal import Decimal
from itertools import groupby
from pathlib import Path
from time import perf_counter

from gom_c01be52b_finance_check import account, final_day, read
from gom_c01be52c1_private_check import EPSILON, MANAGED, ZERO, equal, num
from gom_c01be53_external_diagnose import diagnose, write_rows

EMPTY = Decimal("0.000000001")


def verify_opening_funds(folder):
    """Replay actual legs with the opening funds, including each distinct escrow."""
    snapshots = defaultdict(dict)
    for row in read(folder, "finance_accounts_daily"):
        before, after, lowest = (num(row, key) for key in ("opening", "closing", "min_intraday"))
        assert min(before, after, lowest) >= 0, row
        equal(num(row, "adjustment"), ZERO)
        snapshots[int(row["day"])][account(row)] = (before, after)

    transactions = defaultdict(list)
    rows = (row for row in read(folder, "finance_transactions") if row["kind"] in {"actual","boundary"})
    for (day, tx), legs in groupby(rows, lambda row: (final_day(row), row["transaction_id"])):
        assert day in snapshots, (day,tx)
        transactions[day].append(list(legs))

    for day, roster in snapshots.items():
        balances = {ref: opening for ref, (opening, _) in roster.items()}
        for legs in transactions[day]:
            outgoing = Counter()
            incoming = Counter()
            stall_proceeds = Counter()
            for row in legs:
                payer, payee = account(row, "from_"), account(row, "to_")
                amount = num(row, "amount")
                assert amount >= 0
                if payer == payee:
                    continue
                if payer[0] in MANAGED:
                    outgoing[payer] += amount
                if payee[0] in MANAGED:
                    incoming[payee] += amount
                if row["reason"] == "stall_sale":
                    assert payer[0] == "city_private" and payee[0] == "player"
                    stall_proceeds[payee] += amount
            for ref in outgoing:
                assert outgoing[ref] <= balances.get(ref, ZERO) + stall_proceeds[ref] + EPSILON, (
                    day, ref, outgoing[ref], balances.get(ref, ZERO))
            for ref in outgoing.keys() | incoming.keys():
                balances[ref] = balances.get(ref, ZERO) + incoming[ref] - outgoing[ref]
                assert balances[ref] >= -EPSILON, (day, ref, balances[ref])
        for ref in balances.keys() | roster.keys():
            equal(balances.get(ref, ZERO), roster.get(ref, (ZERO, ZERO))[1])


def cutoffs(folder, master, seed_value, market_pair=None):
    start = perf_counter()
    meta = json.loads((folder / "session.txt").read_text())
    mode = meta["finance_mode"]
    assert meta["schema_version"] == 11
    tables, metrics = diagnose(folder, master, market_pair)
    if mode == "finite":
        verify_opening_funds(folder)
    limits = list(read(folder, "finance_finite_limits"))
    unsold = list(read(folder, "finance_npc_unsold_daily"))
    if mode != "finite":
        assert not limits and not unsold
    for row in limits:
        wanted, feasible, executed = (num(row,key) for key in ("requested","affordable","executed"))
        assert 0 <= executed <= feasible + EPSILON, row
        if row["reason"] == "insufficient_funds":
            assert feasible <= wanted, row
    assert len(unsold) == len({(row["day"], row["npc_id"]) for row in unsold})
    for row in unsold:
        assert int(row["cargo_capacity"]) > 0 and int(row["days_unsold"]) >= 0, row

    private = list(read(folder, "finance_private_daily"))
    npc = list(read(folder, "npc_daily"))
    water = list(read(folder, "water_shipments"))
    public = list(read(folder, "finance_public_spending_daily"))
    trades = list(read(folder, "npc_trades"))
    starts = int(meta["start_day"])
    extra = {key:[] for key in ("limits","city_finance","npc","unsold")}
    for config in tables["comparison"]:
        stop = starts + config["days"]
        label = {k:config[k] for k in ("profile","days")}
        label.update(finance=mode,seed=seed_value)
        rows = [r for r in private if int(r["day"]) <= stop]
        by_city = defaultdict(list)
        for row in rows:
            by_city[row["city_id"]].append(row)
        exhausted_any = exhausted_end = 0
        for city, records in by_city.items():
            exhausted = [r for r in records if num(r,"min_intraday") <= EMPTY]
            exhausted_any += bool(exhausted)
            exhausted_end += num(records[-1],"closing_position") <= EMPTY
            extra["city_finance"].append({**label,"city_id":city,
                "initial":records[0]["opening_position"],"minimum":min(num(r,"min_intraday") for r in records),
                "final":records[-1]["closing_position"],"diagnostic_debt":records[-1]["diagnostic_debt"],
                "days_without_funds":len(exhausted),
                "first_day_without_funds":exhausted[0]["day"] if exhausted else ""})
        rejected = Counter()
        sums = defaultdict(Counter)
        for row in limits:
            if int(row["day"]) > stop:
                continue
            key = (row["activity"],row["stage"],row["payer_type"],row["payer_id"],row["reason"])
            sums[key].update({"count":1,**{field:num(row,field) for field in ("requested","affordable","executed")}})
            if row["reason"] == "insufficient_funds":
                rejected[row["activity"],row["stage"]] += 1
        for (activity,stage,payer_type,payer_id,reason), group in sorted(sums.items()):
            extra["limits"].append({**label,"activity":activity,"stage":stage,"payer_type":payer_type,
                "payer_id":payer_id,"reason":reason,**group})
        groups = defaultdict(list)
        for row in npc:
            if int(row["day"]) <= stop:
                groups[row["npc_id"]].append(row)
        for npc_id, entries in groups.items():
            leftovers = [r for r in unsold if r["npc_id"] == npc_id and int(r["day"]) <= stop]
            final = [r for r in leftovers if int(r["day"]) == stop]
            extra["npc"].append({**label,"npc_id":npc_id,"role":entries[-1]["role"],
                "arrival_count":sum(r["arrived"]=="true" for r in entries),
                "departures":sum(r["departed"]=="true" for r in entries),
                "travel_days":sum(r["enroute"]=="true" for r in entries),
                "closing_cash":entries[-1]["cash"],"unsold_npc_days":len(leftovers),
                "max_days_unsold":max((int(r["days_unsold"]) for r in leftovers),default=0),
                "ending_unsold_capacity":sum(int(r["cargo_capacity"]) for r in final)})
        for row in unsold:
            if int(row["day"]) <= stop:
                extra["unsold"].append({**label,**row})
        water_rows = [r for r in water if int(r["day"]) <= stop]
        config.update(label)
        config.update(exhausted_cities=exhausted_any,ending_exhausted_cities=exhausted_end,
            city_private_days_without_funds=sum(r["days_without_funds"] for r in extra["city_finance"] if r["days"]==config["days"]),
            unsold_npc_days=sum(int(r["day"]) <= stop for r in unsold),
            max_days_unsold=max((int(r["days_unsold"]) for r in unsold if int(r["day"]) <= stop),default=0),
            water_received=sum(num(r,"received") for r in water_rows),
            water_lost=sum(num(r,"lost") for r in water_rows),
            commission_insufficient_execution=rejected["commission","commission_execution"],
            npc_sale_limited_arrival=rejected["npc_sale","arrival"],
            npc_sale_limited_retry=rejected["npc_sale","retry"],
            import_limited=rejected["external_import","execution"],
            water_limited=rejected["water","execution"],
            completed_npc_sale_profit=sum(num(r,"net_profit") for r in trades
                if int(r["day"]) <= stop and r["status"] == "complete" and r["net_profit"]),
            public_unpaid=sum(num(r,"unpaid") for r in public if int(r["day"]) <= stop and r["unpaid"]))
    metrics["seconds"] = round(perf_counter() - start, 3)
    return {**tables,**extra}, metrics


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("trace",type=Path)
    parser.add_argument("master",type=Path)
    parser.add_argument("output",type=Path)
    parser.add_argument("seed",type=int)
    parser.add_argument("--market-pair",nargs=3)
    args = parser.parse_args()
    tables, metrics = cutoffs(args.trace,args.master,args.seed,args.market_pair)
    args.output.mkdir(parents=True,exist_ok=True)
    for key,rows in tables.items():
        write_rows(args.output/(key+".csv"),rows)
    (args.output/"metrics.json").write_text(json.dumps(metrics),encoding="utf-8")
