"""Package selected reproducible, compact evidence. Raw traces stay local."""
import argparse
from pathlib import Path
from statistics import median, mean
import hashlib
import json
import re

from gom_c01b3ar2_purchase_check import read_run, compare
from gom_c02a_economy_diagnosis_check import csv_rows, emit, number


def package(root, output):
    output.mkdir(parents=True,exist_ok=True)
    review = ("full", "mid", "long", "sensitivity")
    reports = {}
    for label in review:
        primary = root/(label+".json")
        requested = {"full":360,"mid":720,"long":1440,"sensitivity":360}[label]
        run = read_run(primary,requested)
        reports[label] = (run,json.loads((root/("out-"+label)/"audit.json").read_text()))

    def table(label, name):
        return list(csv_rows(root/("out-"+label)/(name+".csv")))

    def select_markets(data):
        worst = lambda r: number(r,"household_demand")-number(r,"household_consumed")
        chosen = sorted(data,key=worst,reverse=True)[:24]
        chosen += sorted(data,key=lambda r:number(r,"industry_required_full")-number(r,"industry_input"),reverse=True)[:20]
        chosen += sorted(data,key=lambda r:number(r,"above_double_target_days"),reverse=True)[:16]
        unique={(r["city_id"],r["pid"]):r for r in chosen}
        return [unique[k] for k in sorted(unique)]

    def save_table(src, labels=review, dest=None, select=lambda r:r):
        rows=[]
        for label in labels:
            rows.extend(dict(run=label,**r) for r in select(table(label,src)))
        emit(output/((dest or src)+".csv"),rows)

    for name in ("city_accounts","city","product","industry","industry_input","npc","npc_cash_periods",
                 "world_timeseries","external","warehouse","logistics","supply_periods","relay_wait_reasons"):
        save_table(name)
    save_table("water",("full","long"))
    save_table("denials",("full","long"),select=lambda rows: [
        r for r in rows if r["scope"]!="npc" or number(r,"events") >= 100])
    save_table("market_local",dest="market_focus",select=select_markets)
    save_table("order_quotes",dest="order_focus",select=lambda rows:
               sorted(rows,key=lambda r:number(r,"desired_qty_days"),reverse=True)[:24])
    save_table("city_cash_periods",("full","mid","long"),dest="city_cash_periods",select=lambda rows:[
        r for r in rows if r["bucket"]=="90" and (r["kind"]=="city_private" or number(r,"min_intraday")<10)])
    for name in ("opportunity_days","opportunity_top","opportunity_recurrence"):
        save_table(name,("full",))

    comparison=[]
    residuals=[]
    perf=[]
    conditions=[]
    for label,(run,audit) in reports.items():
        private = [r for r in table(label,"city_accounts") if r["account"]=="city_private"]
        public = [r for r in table(label,"city_accounts") if r["account"]=="city_public"]
        npc = table(label,"npc")
        carriers = [r for r in npc if r["role"]=="logistics"]
        x=audit["comparison"][-1]
        city_rates=[number(r,"household_consumed")/number(r,"household_demand") for r in table(label,"city")
                    if number(r,"household_demand")]
        world = table(label,"world_timeseries")
        comparison.append(dict(run=label,days=run["days"],world_opening=world[0]["opening"],
            world_ending=x["world_cash_net"],external_net_out=x["net_outflow"],
            private_open=sum(number(r,"opening") for r in private),private_end=sum(number(r,"ending") for r in private),
            public_funds_end=sum(number(r,"ending") for r in public),
            private_zero_close=sum(number(r,"zero_days")>0 for r in private),
            public_zero_close=sum(number(r,"zero_days")>0 for r in public),
            carriers_zero_end=sum(number(r,"ending")<=1e-6 for r in carriers),
            carriers_zero_experienced=sum(number(r,"zero_days")>0 for r in carriers),
            carriers_cash_end=sum(number(r,"ending") for r in carriers),
            npc_cash_share_profit=sum(number(r,"ending") for r in npc if r["role"]=="profit")/sum(number(r,"ending") for r in npc),
            household_qty_weighted=x["household_fulfillment"],household_city_mean=mean(city_rates),
            household_city_median=median(city_rates),household_city_min=min(city_rates),
            workshop_daily_mean=x["workshop_utilization"],public_payment_fraction=x["public_required_fraction"],
            loaded_moves=audit["loaded_movements"],empty_moves=audit["empty_movements"],load_ratio=audit["load_ratio"],
            direct_qty=audit["direct_quantity"],relay_accepted=audit["relay_reserve"],relay_delivered=audit["relay_deliver"],
            relay_qty=audit["relay_qty_delivered"],relay_pending=audit["backlog_relay"],
            relay_complete_wait_p90=audit["delivered_wait"].get("p90"),storage_fees_g=audit["storage_paid"]))
        residuals.append(dict(run=label,**{k:v for k,v in audit.items() if k.endswith("_error")}))
        meta=json.loads((root/("out-"+label)/"session.json").read_text())
        conditions.append(dict(run=label,seed=run["seed"],initial_rank_money=run["rank_funds"],
            world_opening=world[0]["opening"],player_opening=run["opening"]["player"],
            npc_cash_opening=sum(v["cash"] for v in run["opening"]["npcs"].values()),trace=run["tracking"],
            days=run["days"],start_day=run["start_day"],end_day=run["end_day"],hash_count=len(run["rows"]),
            final_state=run["rows"][-1]["state"],final_orders=run["rows"][-1]["orders"],next_rng=run["rng"],
            sha=meta["sha"],schema=meta["schema_version"]))
        runtime = (root/(label+".log")).read_text()
        loads = re.search(r"^wall=(\S+) cpu_user=(\S+) cpu_sys=(\S+) rss_kib=(\S+)$",runtime,re.M)
        perf.append(dict(run=label,wall_s=loads[1] if loads else "",cpu_user_s=loads[2] if loads else "",
            cpu_sys_s=loads[3] if loads else "",rss_kib=loads[4] if loads else "",step_s=run["step_usec"]/1e6,
            trace_bytes=audit["trace_bytes"],audit_s=audit["audit_elapsed_s"]))
    base=read_run(root/"off120.json",120)
    reg=[]
    for label in ("obs120","red120"):
        observed=read_run(root/(label+".json"),120)
        compare(base,observed,True)
        reg.append(dict(base="off120",trial=label,hashes=121,days=120,next_rng=base["rng"],result="equal"))
    full=reports["full"][0]
    for label in ("full","mid","long"):
        r=reports[label][0]
        assert r["rows"][:121]==base["rows"] and r["opening"]==full["opening"]
        reg.append(dict(base="off120",trial=label+"_prefix",hashes=121,days=120,next_rng="",result="equal"))
    for name,data in (("comparison",comparison),("residuals",residuals),("load",perf),
                      ("conditions",conditions),("observation_regression",reg)):
        emit(output/(name+".csv"),data)
    emit(output/"masters_sha256.csv",[dict(path=str(path),sha256=hashlib.sha256(path.read_bytes()).hexdigest())
         for path in sorted(Path("data").rglob("*.csv"))])
    (output/"baseline_settings.json").write_bytes((root/"out-full"/"session.json").read_bytes())


if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("runs",type=Path)
    parser.add_argument("output",type=Path)
    args=parser.parse_args()
    package(args.runs,args.output)
