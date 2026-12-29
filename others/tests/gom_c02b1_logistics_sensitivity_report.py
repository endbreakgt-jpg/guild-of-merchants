"""Build selected PR33 tables from audited runs and the published PR32 baseline."""
import argparse
from pathlib import Path
import json
import re
from collections import Counter, defaultdict

from gom_c01b3ar2_purchase_check import read_run, compare, rows as trace_rows
from gom_c02a_economy_diagnosis_check import csv_rows, emit, number

PR32 = Path("others/tests/gom_c02a_economy_diagnosis")


def package(root, out):
    out.mkdir(parents=True,exist_ok=True)
    names = ("S0360","A360","B360","C360","D360","E360","B360f","B720","D720","B1440","B750")
    history = {r["run"]:r for r in csv_rows(PR32/"conditions.csv")}
    old_paths = {"mid":"S0720","long":"S01440","sensitivity":"S0750"}
    runs = {}
    conditions, comparisons, residuals, loads, regression = [],[],[],[],[]
    for name in names:
        run_data = json.loads((root/(name+".json")).read_text())
        run = read_run(root/(name+".json"),run_data["days"])
        runs[name] = run
        data = root/("out-"+name)
        stats = json.loads((data/"sensitivity.json").read_text())
        audit = json.loads((data/"audit.json").read_text())
        run_id = dict(run=name,source="PR33")
        comparisons.append(dict(**run_id,**{k:v for k,v in stats.items() if k!="checker_seconds"}))
        residuals.append(dict(**run_id,**{k:v for k,v in audit.items() if k.endswith("_error")}))
        flags = (root/(name+".log")).read_text()
        assert not any(k in flags for k in ("SCRIPT ERROR","Parse Error","Assertion failed"))
        timing=re.search(r"^wall=(\S+) cpu_user=(\S+) cpu_sys=(\S+) rss_kib=(\S+)$",flags,re.M)
        loads.append(dict(**run_id,wall_s=timing[1] if timing else "",rss_kib=timing[4] if timing else "",
                          cpu_user_s=timing[2] if timing else "",cpu_sys_s=timing[3] if timing else "",
                          step_s=run["step_usec"]/1e6,trace_bytes=audit["trace_bytes"],checker_s=stats["checker_seconds"]))
        conditions.append(dict(**run_id,days=run["days"],start_day=120,end_day=run["end_day"],trace=run["tracking"],
            rank_funds=run["rank_funds"],**run["trial_values"],sha=json.loads((data/"session.json").read_text())["sha"],
            seed=run["seed"],hashes=len(run["rows"]),state_hash=run["rows"][-1]["state"],orders_hash=run["rows"][-1]["orders"],
            next_rng=run["rng"]))
    for first,second in (("old120","new120"),("A120off","A120on")):
        a,b=(read_run(root/(name+".json"),120) for name in (first,second))
        compare(a,b,True)
        regression.append(dict(first=first,second=second,days=120,hashes=121,next_rng=a["rng"],result="equal"))
    for first,second in (("B360","B360f"),("B360","B720"),("D360","D720"),("B720","B1440")):
        a,b=runs[first],runs[second]
        assert a["rows"]==b["rows"][:a["days"]+1]
        if a["days"]==b["days"]:
            assert a["rng"]==b["rng"]
        regression.append(dict(first=first,second=second,days=a["days"],hashes=len(a["rows"]),
                               next_rng=a["rng"] if a["days"]==b["days"] else "",result="equal"))
    a=runs["S0360"]
    for key, actual in (("final_state",a["rows"][-1]["state"]),("final_orders",a["rows"][-1]["orders"]),("next_rng",a["rng"])):
        assert str(actual)==history["full"][key], (key,actual,history["full"][key])
    regression.append(dict(first="PR32/full",second="S0360",days=360,
                           hashes="",next_rng=a["rng"],result="same closing hashes"))
    s0_input = runs["S0360"]["opening"]
    for name,run in runs.items():
        assert run["opening"]["npcs"] == s0_input["npcs"] and run["opening"]["player"] == s0_input["player"]
        if name != "B750":
            assert run["opening"] == s0_input
    past_npc=list(csv_rows(PR32/"npc.csv"))
    past_windows=list(csv_rows(PR32/"logistics_periods.csv"))
    mapping = {"household_qty_weighted":"household","workshop_daily_mean":"workshop","public_payment_fraction":"public_paid",
               "carriers_zero_end":"zero_ending","carriers_zero_experienced":"zero_ever","carriers_cash_end":"last_cash_logistics",
               "world_ending":"world_end","external_net_out":"external_out","relay_complete_wait_p90":"wait_p90",
               "relay_delivered":"relay_delivered","relay_pending":"relay_pending","relay_qty":"relay_qty",
               "load_ratio":"load_rate","empty_moves":"empty_moves","loaded_moves":"loaded_moves"}
    for row in csv_rows(PR32/"comparison.csv"):
        if row["run"] not in old_paths:
            continue
        original=row["run"]
        npc = [r for r in past_npc if r["run"]==original and r["role"]=="logistics"]
        final_window = [r for r in past_windows if r["run"]==original][-1]
        travel_quote=number(final_window,"travel_quoted_cost")
        waive=number(final_window,"travel_waived")
        agg_waive=sum(number(r,"travel_waived") for r in npc)
        agg_paid=sum(number(r,"travel_g") for r in npc)
        comparisons.append(dict(run=old_paths[original],source="PR32",trial="S0",days=int(row["days"]),
            rank_funds=int(history[original]["initial_rank_money"]),base=3,cap_day=0.25,travel_day=2,travel_tax=0.05,stay=1,
            **{new:number(row,old) for old,new in mapping.items()},
            paid_reward_trade=sum(number(r,"actual_rewards") for r in npc),
            zero_npc_days=sum(number(r,"zero_days") for r in npc),
            travel_quote=agg_waive+agg_paid,travel_paid=agg_paid,travel_waived=agg_waive,
            travel_waived_rate=agg_waive/(agg_waive+agg_paid),
            notional_cash_delta=sum(number(r,"ending")-number(r,"opening")-number(r,"travel_waived") for r in npc),
            last90_qty=number(final_window,"quantity_delivered"),last90_travel_quote=travel_quote,last90_travel_waived=waive,
            delivered_qty=number(row,"direct_qty")+number(row,"relay_qty")))
    for name,data in (("conditions",conditions),("comparison",comparisons),("residuals",residuals),("load",loads),
                      ("regression",regression)):
        emit(out/(name+".csv"),data)
    spatial, buy = [],[]
    for name in ("S0360","B720","D720","B1440","B750"):
        run = runs[name]
        trace = Path(run["trace"])
        positions = defaultdict(Counter)
        moving = Counter()
        for r in trace_rows(trace,"npc_daily"):
            if r["role"]!="logistics":
                continue
            key=((int(r["day"])-121)//90,r["npc_id"])
            positions[key][r["city_id"]]+=1
            moving[key]+=r["departed"]=="true"
        for (period,npc), locations in sorted(positions.items()):
            city,count=sorted(locations.items(),key=lambda p:(-p[1],p[0]))[0]
            spatial.append(dict(run=name,npc=npc,first_day=121+period*90,last_day=210+period*90,
                                most_common_city=city,observations=count,departures=moving[period,npc]))
        periods = defaultdict(Counter)
        for r in trace_rows(trace,"orders_daily"):
            if r["side"]!="buy" or r["event"]=="CANCELLED":
                continue
            values=periods[(int(r["day"])-121)//90]
            for key in ("desired","adjacent_qty","remote_qty","funds_blocks","capacity_blocks","margin_blocks"):
                values[key]+=number(r,key)
        buy += [dict(run=name,first_day=121+period*90,last_day=210+period*90,**metrics)
                for period,metrics in sorted(periods.items())]
    emit(out/"npc_locations_90.csv",spatial)
    emit(out/"buy_quotes_90.csv",buy)
    for table in ("npc","npc_travel","moves_margin","moves_region","travel","city_burden","city_receipts","city_accounts",
                  "delivery","delivery_periods","orders","denials","npc_cost_periods","npc_cash_periods","world_timeseries","opportunity_days"):
        records=[]
        for name in names:
            if name=="B360f" and table!="opportunity_days":
                continue
            source=root/("out-"+name)/(table+".csv")
            if not source.exists():
                continue
            samples=list(csv_rows(source))
            if table=="delivery":
                samples=sorted(samples,key=lambda r:number(r,"qty"),reverse=True)[:25]
            if table=="denials":
                samples=sorted(samples,key=lambda r:number(r,"events"),reverse=True)[:25]
            if table in ("npc_cost_periods","npc_cash_periods"):
                samples=[r for r in samples if r["bucket"]=="90" or name in ("S0360","B1440")]
            records.extend(dict(run=name,**row) for row in samples)
        if records:
            emit(out/(table+".csv"),records)
    for target, table in (("local_industry","industry_input"),("local_markets","market_local"),("relay_wait_reasons","relay_wait_reasons")):
        records=[]
        for name in names:
            source=root/("out-"+name)/(table+".csv")
            samples=list(csv_rows(source))
            if table=="industry_input":
                samples=[r for r in samples if (r["city_id"],r["pid"]) in (("RE0007","PR002"),("RE0003","PR018"),("RE0012","PR003"))]
            elif table=="market_local":
                samples=[r for r in samples if r["pid"] in ("PR002","PR003","PR018") and r["city_id"] in ("RE0007","RE0003","RE0012")]
            records.extend(dict(run=name,**r) for r in samples)
        emit(out/(target+".csv"),records)


if __name__=="__main__":
    p=argparse.ArgumentParser()
    p.add_argument("root",type=Path)
    p.add_argument("out",type=Path)
    a=p.parse_args()
    package(a.root,a.out)
