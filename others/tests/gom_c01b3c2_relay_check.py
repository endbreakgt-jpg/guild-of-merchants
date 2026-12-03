"""Compare full world hashes and reconcile relay custody from raw finance and freight records."""
import argparse
from collections import Counter, defaultdict
from decimal import Decimal
import json
from pathlib import Path
from time import perf_counter

from gom_c01b3a_industry_demand_check import verify_markets_and_logistics
from gom_c01b3ar2_purchase_check import compare, read_run, rows
from gom_c01be52c1_private_check import equal
from gom_c01be52c3a_finite_check import verify_opening_funds
from gom_c01be53_external_diagnose import diagnose, file_rows


def audit(run, master):
    started = perf_counter()
    trace = Path(run["trace"])
    meta = json.loads((trace / "session.txt").read_text())
    economic, result = diagnose(trace, master, ("RE0001", "RE0007", "PR002"))
    if meta["detail"]:
        result.update(verify_markets_and_logistics(trace, meta))
    if run["finance_mode"] == "finite":
        verify_opening_funds(trace)
    jobs = defaultdict(dict)
    reservations = {}
    fees = defaultdict(Counter)
    warehouse_changes = defaultdict(Counter)
    custody_by_day = defaultdict(list)
    movement_rows = list(rows(trace, "mixed_movements"))
    travel = {(r["movement_id"], r["phase"]): r for r in movement_rows}
    assert len(travel) == len(movement_rows)

    for r in rows(trace, "relay_custody") if meta["schema_version"] == 18 else ():
        jid, phase = r["job"], r["phase"]
        history = jobs[jid]
        assert phase == ["reserve", "unload", "pickup", "deliver"][len(history)]
        if phase == "reserve":
            assert r["storage_id"] not in reservations
            reservations[r["storage_id"]] = r
        else:
            opening = history["reserve"]
            for key in ("source", "hub", "destination", "pid", "qty", "goods", "origin",
                        "first_reward", "second_reward", "first_carrier", "storage_id", "storage_fee"):
                assert r[key] == opening[key]
            assert int(r["day"]) >= int(next(reversed(history.values()))["day"])
        history[phase] = r
        custody_by_day[max(run["start_day"] + 1, int(r["day"]))].append(r)

    transactions = defaultdict(list)
    for r in rows(trace, "finance_transactions"):
        transactions[r["related_id"], r["reason"]].append(r)

    def money(identity, reason, amount, source=None, target=None):
        lines = transactions[identity, reason]
        equal(sum(Decimal(r["amount"]) for r in lines), Decimal(amount))
        for row in lines:
            if source:
                assert (row["from_type"], row["from_id"], row["from_subaccount"]) == source, row
            if target:
                assert (row["to_type"], row["to_id"], row["to_subaccount"]) == target, row
        return lines

    freight = defaultdict(dict)
    for r in rows(trace, "mixed_jobs"):
        assert r["phase"] not in freight[r["job_id"]]
        freight[r["job_id"]][r["phase"]] = r
    expected_incoming = defaultdict(Counter)
    for jid, events in freight.items():
        start = events["accepted"]
        finish = events.get("delivered")
        if not finish and jid not in jobs:
            assert "pending" in events
        first_day = max(run["start_day"]+1,int(start["day"]))
        last_day = int(finish["day"])-1 if finish else run["end_day"]
        for day in range(first_day,last_day+1):
            expected_incoming[day][start["destination"],start["pid"]] += int(start["qty"])
        if jid in jobs:
            continue
        for pocket in ("goods","reward"):
            identity = "job:" + jid
            qty = Decimal(start[pocket])
            escrow = ("escrow",identity,pocket)
            payer = ("city_private",start[pocket+"_city"],"")
            payee = ("city_private",start["source"],"") if pocket == "goods" else ("npc",start["npc"],"")
            money(identity,f"commission_{pocket}_reserve",qty,payer,escrow)
            money(identity,f"commission_{pocket}_pay",qty if finish else 0,escrow,payee)
    if meta["detail"]:
        for r in rows(trace,"logistics_demand_daily"):
            match = expected_incoming[int(r["day"])].pop((r["city_id"],r["pid"]),0)
            assert Decimal(r["incoming_confirmed"]) == match, r
        assert not any(expected_incoming.values())

    rates = {r["city_id"]:Decimal(r["rate"]) for r in file_rows(master / "warehouses.csv")}
    product_sizes = {r["product_id"]:max(1,int(r["carry_size"])) for r in file_rows(master / "products.csv")}
    routes = {}
    for row in file_rows(master / "routes.csv"):
        routes[row["from"], row["to"]] = routes[row["to"], row["from"]] = int(row["days"])
    for jid, history in jobs.items():
        start = history["reserve"]
        a, b, c = (start[k] for k in ("source", "hub", "destination"))
        assert len({a,b,c}) == 3 and (a,c) not in routes
        first = start["npc"]
        assert first == start["first_carrier"]
        first_id = first + "@" + start["day"]
        legs = travel[first_id, "depart"]
        assert (legs["source"], legs["destination"]) == (a,b)
        assert int(legs["arrival"]) == int(start["day"]) + routes[a,b]
        assert freight[jid]["accepted"]["qty"] == start["qty"]
        destination_pays = ("city_private",c,"")
        reward_pays = destination_pays if start["origin"] == "purchase" else ("city_private",a,"")
        ident = "job:" + jid
        goods = Decimal(start["goods"])
        first_reward, second_reward = Decimal(start["first_reward"]), Decimal(start["second_reward"])
        capacity = product_sizes[start["pid"]] * int(start["qty"])
        assert int(start["capacity_used"]) == capacity
        unit_reward = Decimal(str(meta["logistics_reward_per_cap_day"])) * capacity
        basic_reward = Decimal(str(meta["logistics_reward_base"]))
        equal(first_reward,basic_reward + unit_reward * routes[a,b])
        equal(second_reward,basic_reward + unit_reward * routes[b,c])
        equal(Decimal(start["storage_fee"]),rates[b] * capacity * 5)
        equal(Decimal(start["remaining_reward"]),first_reward + second_reward)
        money(ident,"commission_goods_reserve",goods,destination_pays,("escrow",ident,"goods"))
        money(ident,"commission_reward_reserve",first_reward+second_reward,reward_pays,("escrow",ident,"reward"))
        seller = ("city_private",a,"")
        paid_goods = money(ident,"commission_goods_pay",goods if "deliver" in history else 0,("escrow",ident,"goods"),seller)
        payment = first_reward * ("unload" in history) + second_reward * ("deliver" in history)
        reward_lines = money(ident,"commission_reward_pay",payment,("escrow",ident,"reward"))
        actual = [(r["to_id"], Decimal(r["amount"])) for r in reward_lines]
        expected = []
        if "unload" in history:
            assert travel[first_id,"arrive"]["day"] == history["unload"]["day"]
            equal(Decimal(history["unload"]["remaining_reward"]),second_reward)
            if first_reward:
                expected.append((first,first_reward))
        if "pickup" in history:
            pickup = history["pickup"]
            assert pickup["npc"] != first
            second_id = f"relay:{jid}:{pickup['day']}"
            leg = travel[second_id,"depart"]
            assert (leg["source"], leg["destination"]) == (b,c)
            assert int(leg["arrival"]) == int(pickup["day"]) + routes[b,c]
            for movement_id in (first_id,second_id):
                quoted = travel[movement_id,"depart"]
                paid = sum(Decimal(t["amount"]) for (key, reason), lines in transactions.items()
                           if key == movement_id and reason.startswith("carrier_travel") for t in lines)
                equal(paid,Decimal(quoted["travel_paid"]))
        if "deliver" in history:
            delivery = history["deliver"]
            assert delivery["npc"] == pickup["npc"]
            assert int(delivery["day"]) >= int(leg["arrival"])
            assert freight[jid]["delivered"]["qty"] == start["qty"]
            if goods:
                assert paid_goods[0]["day"] == delivery["day"]
            if second_reward:
                expected.append((pickup["npc"],second_reward))
        assert len(actual) == len(expected), (jid, actual, expected)
        for (actual_npc, actual_amount), (npc, amount) in zip(actual,expected):
            assert actual_npc == npc
            equal(actual_amount,amount)

    for r in rows(trace,"warehouse_events"):
        wid = r["id"]
        if wid not in reservations:
            continue
        history = fees[wid]
        event = r["event"]
        assert r["job"] == reservations[wid]["job"]
        current = Decimal(r["charged"])
        rate = Decimal(r["prepaid"]) / 5
        if event == "reserve":
            assert history["reserve"] == 0
            equal(current,Decimal(0))
        if event == "relay_unload":
            assert history["unload"] == 0 and history["reserve"] == 1
            history["unload"] = 1
            warehouse_changes[int(r["day"])][r["pid"]] += int(r["qty"])
        if event == "daily":
            assert history["unload"] == 1
            history["expected"] += rate
        if event == "handoff":
            warehouse_changes[int(r["day"])][r["pid"]] -= int(r["qty"])
        history[event] += 1
        equal(current,Decimal(history["expected"]))
        equal(current,Decimal(r["paid"])+Decimal(r["unpaid"]))
        for field in ("prepaid","held","paid","unpaid"):
            history[field] = Decimal(r[field])
        history["refund"] += Decimal(r["refund"])

    for wid, r in reservations.items():
        state = fees[wid]
        assert state["reserve"] == 1 and state["relay_unload"] == int("unload" in jobs[r["job"]])
        storage = "warehouse:" + wid
        payer = ("city_private",r["destination"] if r["origin"] == "purchase" else r["source"],"")
        hub = ("city_private",r["hub"],"")
        escrow = ("escrow",storage,"storage")
        money(storage,"warehouse_prepay",r["storage_fee"],payer,escrow)
        money(storage,"warehouse_refund",state["refund"],escrow,payer)
        paid = sum(Decimal(line["amount"]) for reason in ("warehouse_daily_paid","warehouse_extend_paid")
                   for line in transactions[storage,reason])
        equal(paid,state["paid"])
        for reason, source in (("warehouse_daily_paid",escrow),("warehouse_extend_paid",payer)):
            for line in transactions[storage,reason]:
                assert (line["from_type"],line["from_id"],line["from_subaccount"]) == source
                assert (line["to_type"],line["to_id"],line["to_subaccount"]) == hub
        assert state["held"] >= 0

    for r in rows(trace,"product_balance_daily"):
        assert Decimal(r["closing_warehouse"])-Decimal(r["opening_warehouse"]) == warehouse_changes[int(r["day"])][r["pid"]]
    capacity_rows = {(int(r["day"]),r["city"]):r for r in rows(trace,"warehouse_daily")}
    live = {}
    for day in range(run["start_day"] + 1,run["end_day"] + 1):
        for r in custody_by_day[day]:
            if r["phase"] == "deliver":
                live.pop(r["job"])
            else:
                live[r["job"]] = r
        occupied = Counter()
        reserved = Counter()
        for r in live.values():
            if r["phase"] == "reserve":
                reserved[r["hub"]] += int(r["capacity_used"])
            elif r["phase"] == "unload":
                occupied[r["hub"]] += int(r["capacity_used"])
        for hub in occupied.keys() | reserved.keys():
            row = capacity_rows[day,hub]
            assert int(row["used"]) == occupied[hub] and int(row["reserved"]) == reserved[hub]
    for r in capacity_rows.values():
        assert 0 <= int(r["used"]) + int(r.get("reserved",0)) <= int(r["capacity"])
    stages = Counter(r for history in jobs.values() for r in history)
    paths = defaultdict(Counter)
    for history in jobs.values():
        start = history["reserve"]
        key = (start["source"],start["hub"],start["destination"],start["origin"])
        stats = paths[key]
        stats["accepted"] += 1
        stats["delivered"] += int("deliver" in history)
        stats["quantity"] += int(start["qty"])
        if "deliver" in history:
            stats["delivered_quantity"] += int(start["qty"])
            stats["days_total"] += int(history["deliver"]["day"]) - int(start["day"])
            stats["reward_paid"] += float(start["first_reward"]) + float(start["second_reward"])
    path_rows = [dict(zip(("source","hub","destination","origin"),key),**value)
                 for key,value in sorted(paths.items())]
    moved = [r for r in movement_rows if r["phase"] == "depart"]
    travel_rows = list(rows(trace,"finance_npc_recirculation_daily"))
    empty = [r for r in travel_rows if r["kind"] == "empty"]
    full_npcs = list(rows(trace,"npc_daily"))
    last = [r for r in full_npcs if int(r["day"]) == run["end_day"] and r["role"] == "logistics"]
    waits = list(rows(trace,"relay_wait")) if meta["schema_version"] == 18 else []
    result = dict(result, **{f"relay_{k}":stages[k] for k in ("reserve","unload","pickup","deliver")},
                  backlog_relay=stages["reserve"]-stages["deliver"],
                  relay_qty_delivered=sum(int(j["deliver"]["qty"]) for j in jobs.values() if "deliver" in j),
                  relay_max_wait=max((int(row["waiting_days"]) for row in waits),default=0),
                  relay_reasons=Counter(row["reason"] for row in waits),
                  storage_paid=str(sum(f["paid"] for f in fees.values())),
                  storage_refunded=str(sum(f["refund"] for f in fees.values())),
                  direct_deliveries=sum("delivered" in j for jid,j in freight.items() if jid not in jobs),
                  direct_quantity=sum(int(j["delivered"]["qty"]) for jid,j in freight.items() if jid not in jobs and "delivered" in j),
                  loaded_movements=len(moved),
                  empty_movements=len(empty),
                  loaded_paid=sum(float(r["travel_paid"]) for r in moved),
                  empty_paid=sum(float(r["paid"]) for r in empty),
                  load_ratio=sum(int(r["capacity_used"]) for r in moved)/max(1,sum(int(r["npc_capacity"]) for r in moved)),
                  mixed_reward_pay=sum(Decimal(r["amount"]) for (key,reason), line in transactions.items()
                                       if key.startswith("job:") and reason == "commission_reward_pay" for r in line),
                  carrier_cash_end=sum(float(r["cash"]) for r in last),
                  paths=path_rows,
                  analysis_s=round(perf_counter()-started,3),
                  comparison=economic["comparison"])
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("days",type=int)
    parser.add_argument("run",type=Path)
    parser.add_argument("--equal",type=Path)
    parser.add_argument("--audit",type=Path)
    args = parser.parse_args()
    run = read_run(args.run,args.days)
    if args.equal:
        compare(run,read_run(args.equal,args.days),True)
    if args.audit:
        result = audit(run,Path("data"))
        args.audit.write_text(json.dumps(result,indent=2,default=str) + "\n")
    print("OK")


if __name__ == "__main__":
    main()
