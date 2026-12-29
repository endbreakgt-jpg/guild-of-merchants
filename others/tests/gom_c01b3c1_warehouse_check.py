"""Replay warehouse occupancy, fees and escrow movements from independent trace rows."""
import argparse
from collections import Counter, defaultdict
from decimal import Decimal
import json
from pathlib import Path
from time import perf_counter

from gom_c01b3ar1_orders_check import write
from gom_c01b3ar2_purchase_check import compare, read_run, rows
from gom_c01b3a_industry_demand_check import verify_markets_and_logistics
from gom_c01be52c1_private_check import equal
from gom_c01be52c3a_finite_check import verify_opening_funds
from gom_c01be53_external_diagnose import diagnose

ZERO = Decimal(0)


def audit(run, master, out):
    started = perf_counter()
    trace = Path(run["trace"])
    meta = json.loads((trace / "session.txt").read_text())
    assert meta["schema_version"] == 17 and meta["warehouse_mode"] == "basic_v1"
    _, check = diagnose(trace, master, ("RE0004", "RE0003", "PR002"))
    if meta["detail"]:
        check.update(verify_markets_and_logistics(trace, meta))
    if meta["finance_mode"] == "finite":
        verify_opening_funds(trace)

    entries = {}
    held = Counter()
    city_totals = defaultdict(Counter)
    owner_totals = defaultdict(Counter)
    changes = defaultdict(Counter)
    escrow_changes = defaultdict(Counter)
    payer_totals = defaultdict(Counter)
    storage_lines = defaultdict(list)
    stages = {}
    storage_finance = defaultdict(Counter)
    relay_finance = defaultdict(Counter)
    for row in rows(trace, "finance_transactions"):
        if row["related_id"].startswith("warehouse:"):
            assert row["reason"] in ("warehouse_prepay", "warehouse_daily_paid",
                                      "warehouse_extend_paid", "warehouse_refund")
            storage_finance[row["related_id"]][row["reason"]] += Decimal(row["amount"])
            storage_lines[row["related_id"]].append(row)
        elif row["related_id"].startswith("job:"):
            relay_finance[row["related_id"]][row["reason"]] += Decimal(row["amount"])
    for r in rows(trace, "warehouse_events"):
        wid, phase = r["id"], r["event"]
        day = int(r["day"]) + int(r["phase"] == "between_days")
        quantity = int(r["qty"])
        refund = Decimal(r["refund"])
        owner = (r["owner_type"], r["owner_id"])
        city = city_totals[r["city"]]
        payer = payer_totals[r["payer_type"],r["payer_id"]]
        totals = owner_totals[owner]
        city[phase] += 1
        totals[phase] += 1
        if phase == "deposit":
            assert wid not in entries
            until = int(r["until"])
            prepaid = Decimal(r["prepaid"])
            rate = prepaid / (quantity * int(r["size"]) * (until-int(r["day"])))
            assert rate >= 0 and quantity > 0
            e = dict(row=r, qty=quantity, rate=rate, charge=ZERO, paid=ZERO, held=prepaid,
                     refund=ZERO, remaining=True, last=int(r["day"]))
            entries[wid] = e
            changes[day][r["pid"]] += quantity
            escrow_changes[day][wid] += prepaid
            city["quantity_deposited"] += quantity
            totals["quantity_deposited"] += quantity
            if r["kind"] == "relay":
                assert r["job"] not in stages
                stages[r["job"]] = [r]
        else:
            e = entries[wid]
            assert e["remaining"]
            assert all(e["row"][field] == r[field] for field in
                       ("kind","pid","city","owner_id","payer_id","job","final_city"))
            if phase == "daily":
                assert int(r["day"]) == e["last"] + 1
                e["last"] = int(r["day"])
                e["charge"] += e["qty"] * int(r["size"]) * e["rate"]
                assert 0 <= quantity <= e["qty"]
                e["qty"] -= quantity
                city["decay_qty"] += quantity
                totals["decay_qty"] += quantity
                changes[day][r["pid"]] -= quantity
                if e["qty"] == 0 and Decimal(r["unpaid"]) == 0:
                    e["remaining"] = False
            elif phase in ("withdraw", "handoff"):
                assert e["qty"] == quantity and Decimal(r["unpaid"]) == 0 and Decimal(r["held"]) == 0
                changes[day][r["pid"]] -= quantity
                e["remaining"] = False
                if phase == "handoff":
                    assert r["kind"] == "relay" and r["receiver"]
                    stages[r["job"]].append(r)
            else:
                assert phase == "closed"
            paid = Decimal(r["paid"])
            delta = paid-e["paid"]
            assert delta >= 0
            city["income"] += float(delta)
            totals["fees_for_owned_goods"] += float(delta)
            payer["paid"] += float(delta)
            e["paid"] = paid
            balance = Decimal(r["held"])
            escrow_changes[day][wid] += balance-e["held"]
            e["held"] = balance
            e["refund"] += refund
            city["refunded"] += float(refund)
            totals["refund_for_owned_goods"] += float(refund)
            payer["refunded"] += float(refund)
        equal(Decimal(r["charged"]), e["charge"])
        equal(Decimal(r["unpaid"]), e["charge"]-e["paid"])
        equal(Decimal(r["held"]), e["held"])
        city["unpaid_max"] = max(city["unpaid_max"],float(r["unpaid"]))
        totals["unpaid_max"] = max(totals["unpaid_max"],float(r["unpaid"]))
    for wid, e in entries.items():
        ident = "warehouse:"+wid
        ledger = storage_finance[ident]
        payer = (e["row"]["payer_type"],e["row"]["payer_id"],"")
        city = ("city_private",e["row"]["city"],"")
        storage = ("escrow",ident,"storage")
        expected = {"warehouse_prepay":(payer,storage),"warehouse_daily_paid":(storage,city),
                    "warehouse_extend_paid":(payer,city),"warehouse_refund":(storage,payer)}
        for line in storage_lines[ident]:
            left = tuple(line["from_"+f] for f in ("type","id","subaccount"))
            right = tuple(line["to_"+f] for f in ("type","id","subaccount"))
            assert (left,right) == expected[line["reason"]]
        equal(ledger["warehouse_prepay"], Decimal(e["row"]["prepaid"]))
        equal(ledger["warehouse_daily_paid"]+ledger["warehouse_extend_paid"], e["paid"])
        equal(ledger["warehouse_refund"], e["refund"])
        equal(e["held"], ledger["warehouse_prepay"]-ledger["warehouse_daily_paid"]-ledger["warehouse_refund"])
        if e["remaining"]:
            city_totals[e["row"]["city"]]["unpaid_end"] += float(e["charge"]-e["paid"])

    job_events = defaultdict(dict)
    for r in rows(trace,"mixed_jobs"):
        assert r["phase"] not in job_events[r["job_id"]]
        job_events[r["job_id"]][r["phase"]] = r
    for jid, job in job_events.items():
        original = job["accepted"]
        end = job.get("delivered",job.get("pending"))
        if jid not in stages:
            assert len(job) == 2 and end is not None
        if end:
            for field in ("pid","qty","goods","reward","goods_city","reward_city","source","destination"):
                assert end[field] == original[field]
        ledger = relay_finance["job:"+jid]
        for pocket in ("goods","reward"):
            equal(ledger[f"commission_{pocket}_reserve"],Decimal(original[pocket]))
            amount = Decimal(original[pocket]) if "delivered" in job else ZERO
            equal(ledger[f"commission_{pocket}_pay"],amount)
    for jid, history in stages.items():
        job = job_events[jid]
        original = job["accepted"]
        assert history[0]["day"] == original["day"]
        assert history[0]["final_city"] == original["destination"]
        if len(history) == 2:
            resumed = job["resumed"]
            assert resumed["npc"] == history[1]["receiver"]
            for field in ("pid","qty","goods","reward","goods_city","reward_city"):
                assert resumed[field] == original[field]
        else:
            assert "resumed" not in job and "delivered" not in job
    for r in rows(trace,"product_balance_daily"):
        key = int(r["day"])
        equal(Decimal(r["closing_warehouse"])-Decimal(r["opening_warehouse"]), changes[key].pop(r["pid"],0))
    for r in rows(trace,"finance_world_daily"):
        held.update(escrow_changes[int(r["day"])])
        equal(Decimal(r["storage_escrow"]), sum(held.values()))
    assert not any(changes.values())
    for r in rows(trace,"warehouse_daily"):
        city = city_totals[r["city"]]
        city["capacity"] = int(r["capacity"])
        city["max_used"] = max(city["max_used"],int(r["used"]))
        city["used_capacity_days"] += int(r["used"])
        assert 0 <= int(r["used"]) <= int(r["capacity"])
    for city in city_totals.values():
        city["mean_used"] = city["used_capacity_days"]/run["days"]
    rejects = Counter(row["reason"] for row in rows(trace,"warehouse_rejections"))
    write(out/"cities.csv", [dict(city=key,**v) for key,v in sorted(city_totals.items())])
    write(out/"owners.csv", [dict(owner_type=t,owner=k,**v) for (t,k),v in sorted(owner_totals.items())])
    write(out/"payers.csv", [dict(payer_type=t,payer=k,**v) for (t,k),v in sorted(payer_totals.items())])
    write(out/"rejections.csv", [dict(reason=k,count=v) for k,v in sorted(rejects.items())])
    check["analysis_seconds"] = round(perf_counter()-started,3)
    check["relays_parked"] = len(stages)
    check["relays_handed_off"] = sum(len(v)==2 for v in stages.values())
    check["relays_delivered"] = sum("delivered" in job_events[jid] for jid in stages)
    check["warehouse_events"] = sum(sum(v[k] for k in ("deposit","daily","closed","withdraw","handoff")) for v in city_totals.values())
    (out/"reconciliation.txt").write_text(json.dumps(check,indent=2)+"\n")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("days",type=int)
    p.add_argument("run",type=Path)
    p.add_argument("--equal",type=Path)
    p.add_argument("--analysis",type=Path)
    p.add_argument("--master",type=Path,default=Path("data"))
    args = p.parse_args()
    run = read_run(args.run,args.days)
    if args.equal:
        compare(run,read_run(args.equal,args.days),True)
    if args.analysis:
        args.analysis.mkdir(parents=True,exist_ok=True)
        audit(run,args.master,args.analysis)
    print("OK")
