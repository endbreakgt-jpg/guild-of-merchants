"""Join accepted jobs, journeys and posted legs. Emit only compact comparisons."""
import argparse
from collections import Counter, defaultdict
from pathlib import Path
import json
import math
from time import perf_counter

from gom_c01b3ar2_purchase_check import compare, read_run, rows
from gom_c01be52c1_private_check import final_day
from gom_c02a_economy_diagnosis_check import aggregate, csv_rows, emit, number

EPS = 1e-6
SHA = "b4121d821590cacfcc24fcc4798cf4dfb5862cc4"
TRIALS = {"S0": (3,0.25,2), "A": (4,0.25,2), "B": (5,0.25,2),
          "C": (3,0.35,2), "D": (3,0.50,2), "E": (3,0.25,1.5)}
# World.rank_travel_multipliers, used by the unmodified world.tscn.
RANK = (0, 0.85, 0.90, 0.95, 1, 1.05, 1.10, 1.15, 1.20, 1.25, 1.30)


def near(a, b, context):
    assert math.isfinite(a) and math.isfinite(b) and abs(a-b) <= EPS, (context,a,b)


def audit_travel(run, out):
    trace = Path(run["trace"])
    settings = run["trial_values"]
    base, proportional, daily = TRIALS[run["trial"]]
    assert (settings["base"],settings["cap_day"],settings["travel_day"]) == (base,proportional,daily)
    assert settings["travel_tax"] == 0.05 and settings["stay"] == 1
    meta = json.loads((trace/"session.txt").read_text())
    assert meta["trial_values"] == settings and meta["trial"] == run["trial"]
    assert meta["logistics_reward_base"] == base and meta["logistics_reward_per_cap_day"] == proportional
    for k,v in dict(demand_mode="B",order_mode="mixed_v1",warehouse_mode="basic_v1",relay_mode="relay_v2",
                    finance_mode="finite",logistics_demand_mode="demand_v1",logistics_demand_days=5,
                    external_trade_mode="external",external_trade_profile="balanced_v1",
                    effective_npc_recirculation="extended",effective_public_spending="extended").items():
        assert meta[k] == v, (k,meta[k],v)
    city_master = {r["city_id"]:r for r in csv_rows(Path("data/cities.csv"))}
    for city, opening in run["opening"]["cities"].items():
        near(opening,int(city_master[city]["CityRANK"])*run["rank_funds"],city)
    assert len(run["opening"]["npcs"]) == 9 and all(n["cash"]==200 for n in run["opening"]["npcs"].values())
    routes = {}
    for r in csv_rows(Path("data/routes.csv")):
        routes[r["from"],r["to"]] = routes[r["to"],r["from"]] = (int(r["days"]),float(r["toll"]))
    recoveries = {(int(r["day"]),r["npc"]) for r in rows(trace,"relay_recovery") if r["event"]=="depart"}
    relay = defaultdict(dict)
    for r in rows(trace,"relay_custody"):
        relay[r["job"]][r["phase"]] = r
    accepted = {}
    move_rewards = defaultdict(Counter)
    deliveries = defaultdict(Counter)
    deliveries_by_window = defaultdict(Counter)
    seen_jobs = set()
    for r in rows(trace,"mixed_jobs"):
        job = r["job_id"]
        if r["phase"] == "accepted":
            accepted[job]=r
            bucket=move_rewards[r["movement_id"]]
            reward=number(r,"reward")
            travel_days=int(r["arrival"])-int(r["accepted"])
            unit=number(r,"capacity_used")*proportional
            if job in relay:
                c=relay[job]["reserve"]; a,b,z=(c[k] for k in ("source","hub","destination"))
                first=base+unit*routes[a,b][0]
                second=base+unit*routes[b,z][0]
                near(first,number(c,"first_reward"),job)
                near(second,number(c,"second_reward"),job)
                near(first+second,reward,job)
                bucket["relay_first"] += first
            else:
                near(base+unit*travel_days,reward,job)
                bucket["direct"] += reward
            bucket["jobs"]+=1
        if r["phase"] == "resumed" and job in relay:
            move_rewards[r["movement_id"]]["relay_second"] += number(relay[job]["reserve"],"second_reward")
            move_rewards[r["movement_id"]]["jobs"] += 1
        if r["phase"] == "delivered":
            assert job not in seen_jobs
            seen_jobs.add(job)
            dest=deliveries[r["destination"],r["pid"],"relay" if job in relay else "direct"]
            dest["jobs"]+=1
            dest["qty"]+=number(r,"qty")
            for length in (30,90):
                dest=deliveries_by_window[length,(int(r["day"])-121)//length]
                dest["jobs"]+=1
                dest["qty"]+=number(r,"qty")
    movement={}
    for r in rows(trace,"mixed_movements"):
        if r["phase"]=="depart":
            key=(int(r["day"]),r["npc"])
            rewards=move_rewards[r["movement_id"]]
            assert key not in movement and rewards["jobs"] == int(r["jobs"]), (key,rewards)
            kind=next(k for k in ("relay_first","relay_second","direct") if rewards[k]>0)
            movement[key] = (r["source"],r["destination"],kind,int(r["arrival"])-int(r["departure"]),
                             number(r,"capacity_used"),rewards[kind],r["movement_id"])
    for r in rows(trace,"npc_empty_moves"):
        if r["phase"]=="depart":
            key=(int(r["day"]),r["npc_id"])
            assert key not in movement
            movement[key]=(r["src"],r["dst"],"recovery" if key in recoveries else "ordinary_empty",
                           int(r["days"]),0,0,r["move_id"])

    ledger=defaultdict(Counter)
    payer=defaultdict(Counter)
    cash_by_period=defaultdict(Counter)
    city_receipts=defaultdict(Counter)
    for r in rows(trace,"finance_transactions"):
        if r["kind"]!="actual":
            continue
        amount=number(r,"amount")
        reason=r["reason"]
        actor=r["from_id"]
        if reason.startswith("carrier_travel_"):
            key=(final_day(r),actor)
            ledger[key][reason.removeprefix("carrier_travel_")]+=amount
        if reason.startswith(("carrier_travel_","npc_travel_","npc_stay_","npc_extra_")):
            city_receipts[r["to_id"]][r["to_type"]+"_"+reason]+=amount
        if reason.startswith(("commission_","warehouse_")):
            if r["from_type"]=="city_private":
                job=accepted.get(r["related_id"].removeprefix("job:"),{})
                payer[actor,job.get("origin","storage")][reason]+=amount
            elif reason in ("commission_goods_pay","commission_reward_pay"):
                job=accepted[r["related_id"].removeprefix("job:")]
                city=job["goods_city"] if reason=="commission_goods_pay" else job["reward_city"]
                payer[city,job["origin"]][reason]+=amount
            elif reason=="warehouse_refund":
                payer[r["to_id"],"storage"][reason]+=amount
        if r["to_type"]=="npc" and reason=="commission_reward_pay":
            for length in (30,90):
                cash_by_period[length,(final_day(r)-121)//length,r["to_id"]]["reward_paid"]+=amount

    costs=defaultdict(Counter)
    by_npc=defaultdict(Counter)
    move_stats=defaultdict(Counter)
    regional=defaultdict(Counter)
    capacities = {(int(r["day"]),r["npc_id"]):number(r,"capacity")
                  for r in rows(trace,"npc_daily") if r["role"]=="logistics"}
    categories=set()
    for r in rows(trace,"finance_npc_recirculation_daily"):
        day=int(r["day"])
        actor=r["npc_id"]
        kind=r["kind"]
        if kind not in ("mixed","empty"):
            if kind in ("npc_stay_service","npc_extra_service"):
                for length in (30,90):
                    group=cash_by_period[length,(day-121)//length,actor]
                    for f in ("quoted_cost","paid","waived"):
                        group[kind+"_"+f]+=number(r,f)
            continue
        key=(day,actor)
        a,b,kind,length,used,reward,ident=movement.pop(key)
        assert b==r["city_id"] and length==routes[a,b][0]
        rank=RANK[int(city_master[b]["CityRANK"])]
        quote = length*daily*rank+used*settings["travel_tax"]*rank+routes[a,b][1]
        paid=number(r,"paid")
        waived=number(r,"waived")
        labels=ledger.pop(key,{})
        near(quote,number(r,"quoted_cost"),ident)
        near(paid,min(quote,number(r,"cash_before")),ident)
        near(paid,sum(labels.values()),ident)
        near(paid+waived,quote,ident)
        taxes = used*settings["travel_tax"]*rank
        toll = routes[a,b][1]
        for field, portion in (("service",length*daily*rank),("tax",taxes),("toll",toll)):
            near(float(labels.get(field,0)),portion*paid/quote,ident+":"+field)
        slots=capacities[key]
        values=dict(moves=1,days=length,used=used,slots=slots,capacity_day_used=length*used,
                    capacity_days=length*slots,
                    reward_committed=reward,quote=quote,paid=paid,waived=waived,
                    waived_moves=int(waived>EPS),loss_moves=int(reward<quote-EPS),margin_before_stay=reward-quote)
        costs[kind].update(values)
        by_npc[actor,kind].update(values)
        regional[city_master[b]["province"],kind].update(values)
        if kind in ("direct","relay_first","relay_second"):
            size="1-5" if used<=5 else "6-15" if used<=15 else "16+"
            span="1" if length==1 else "2-3" if length<=3 else "4+"
            move_stats[kind,size,span].update(values)
        categories.add(kind)
        for span in (30,90):
            group=cash_by_period[span,(day-121)//span,actor]
            group["travel_paid"]+=paid
            group["travel_waived"]+=waived
            group["travel_quote"]+=quote
    assert not movement and not ledger, (list(movement)[:3],list(ledger)[:3])

    summaries = list(csv_rows(out/"npc.csv"))
    for r in summaries:
        actor=r["npc_id"]
        r["cash_delta"]=number(r,"ending")-number(r,"opening")
        r["net_with_unwaived_travel"]=r["cash_delta"]-number(r,"travel_waived")
        if r["role"]=="logistics":
            near(number(r,"travel_g"),sum(by_npc[actor,k]["paid"] for k in categories),actor)
        near(number(r,"trace_net"),r["cash_delta"],actor)
    emit(out/"npc.csv",summaries)
    emit(out/"npc_travel.csv",[dict(npc=n,kind=k,**v) for (n,k),v in sorted(by_npc.items())])
    emit(out/"travel.csv",[dict(kind=k,**v) for k,v in sorted(costs.items())])
    emit(out/"moves_margin.csv",[dict(kind=k,size_band=s,days_band=d,**v) for (k,s,d),v in sorted(move_stats.items())])
    emit(out/"moves_region.csv",[dict(province=p,kind=k,**v) for (p,k),v in sorted(regional.items())])
    emit(out/"delivery.csv",[dict(city=c,product=p,kind=k,**v) for (c,p,k),v in sorted(deliveries.items())])
    emit(out/"city_burden.csv",[dict(city=c,origin=o,**v) for (c,o),v in sorted(payer.items())])
    emit(out/"city_receipts.csv",[dict(city=c,**v) for c,v in sorted(city_receipts.items())])
    emit(out/"npc_cost_periods.csv",[dict(npc=n,bucket=length,first_day=121+i*length,last_day=min(run["end_day"],120+(i+1)*length),**v)
                                      for (length,i,n),v in sorted(cash_by_period.items())])
    emit(out/"delivery_periods.csv",[dict(bucket=length,first_day=121+i*length,last_day=min(run["end_day"],120+(i+1)*length),**v)
                                      for (length,i),v in sorted(deliveries_by_window.items())])
    totals=Counter()
    for v in costs.values():
        totals.update(v)
    closing=dict()
    for r in rows(trace,"finance_world_daily"):
        if int(r["day"])==run["end_day"]:
            closing=r
            break
    for field in ("reward","goods"):
        held=sum(v["commission_"+field+"_reserve"]-v["commission_"+field+"_pay"] for v in payer.values())
        near(held,number(closing,field+"_escrow"),field+" escrow closing")
    started_90=(run["days"]-1)//90
    direct=[v for k,v in costs.items() if k in ("direct","relay_first","relay_second")]
    freight=[r for r in summaries if r["role"]=="logistics"]
    cities=list(csv_rows(out/"city_accounts.csv"))
    local=list(csv_rows(out/"city.csv"))
    out_meta=json.loads((out/"audit.json").read_text())
    econ=out_meta["comparison"][-1]
    data=dict(trial=run["trial"],days=run["days"],rank_funds=run["rank_funds"],
        **settings,travel_quote=totals["quote"],travel_paid=totals["paid"],travel_waived=totals["waived"],
        travel_waived_rate=totals["waived"]/max(EPS,totals["quote"]),
        zero_ending=sum(number(r,"ending")<=EPS for r in freight),zero_ever=sum(number(r,"zero_days")>0 for r in freight),
        zero_npc_days=sum(number(r,"zero_days") for r in freight),
        last_cash_logistics=sum(number(r,"ending") for r in freight),last_cash_profit=sum(number(r,"ending") for r in summaries if r["role"]=="profit"),
        notional_cash_delta=sum(number(r,"net_with_unwaived_travel") for r in freight),
        reward_paid=sum(number(r,"actual_rewards") for r in freight),move_reward_face=sum(v["reward_committed"] for v in direct),
        reward_reserved=sum(v["commission_reward_reserve"] for v in payer.values()),
        end_reward_escrow=number(closing,"reward_escrow"),end_goods_escrow=number(closing,"goods_escrow"),
        end_storage_escrow=number(closing,"storage_escrow"),
        city_travel_service=sum(v["city_private_carrier_travel_service"]+v["city_private_npc_travel_service"] for v in city_receipts.values()),
        city_travel_tax_toll=sum(v[k] for v in city_receipts.values() for k in
            ("city_public_carrier_travel_tax","city_public_carrier_travel_toll","city_public_npc_travel_tax","city_public_npc_travel_toll")),
        paid_reward_trade=sum(v["commission_reward_pay"] for v in payer.values()),
        empty_moves=costs["ordinary_empty"]["moves"]+costs["recovery"]["moves"],
        recovery_moves=costs["recovery"]["moves"],loaded_moves=sum(v["moves"] for v in direct),
        loaded_losses=sum(v["loss_moves"] for v in direct),
        delivered_qty=sum(v["qty"] for v in deliveries.values()),
        last90_qty=deliveries_by_window[90,started_90]["qty"],
        destination_cities=len({key[0] for key in deliveries}),
        relay_delivered=out_meta["relay_deliver"],relay_pending=out_meta["backlog_relay"],
        relay_qty=out_meta["relay_qty_delivered"],wait_p90=out_meta["delivered_wait"].get("p90",0),
        load_rate=out_meta["load_ratio"],household=econ["household_fulfillment"],
        workshop=econ["workshop_utilization"],public_paid=econ["public_required_fraction"],
        external_out=econ["net_outflow"],world_end=econ["world_cash_net"],
        private_zero_cities=sum(r["account"]=="city_private" and number(r,"zero_days")>0 for r in cities),
        public_zero_cities=sum(r["account"]=="city_public" and number(r,"zero_days")>0 for r in cities))
    data["all_movement_load_rate"]=totals["used"]/max(1,totals["slots"])
    data["capacity_day_load_rate"]=totals["capacity_day_used"]/max(1,totals["capacity_days"])
    data["financial_rejection_observations"]=sum(number(r,"events") for r in csv_rows(out/"denials.csv") if r["scope"]=="finance")
    data["relay_accepted"]=out_meta["relay_reserve"]
    orders=defaultdict(Counter)
    for r in csv_rows(out/"order_quotes.csv"):
        k=r["side"]
        for field in ("desired_qty_days","allocated_qty","unassigned_qty_days",
                      "adjacent_single_quote_qty_days","remote_single_quote_qty_days","funds_blocks_sum","route_blocks_sum"):
            orders[k][field]+=number(r,field)
    emit(out/"orders.csv",[dict(side=k,**v) for k,v in sorted(orders.items())])
    for city in ("RE0007","RE0003"):
        r=next(x for x in local if x["city_id"]==city)
        data[city+"_household"]=number(r,"household_consumed")/number(r,"household_demand")
    return data


def main():
    p=argparse.ArgumentParser()
    p.add_argument("run",type=Path)
    p.add_argument("days",type=int)
    p.add_argument("--equal",type=Path)
    p.add_argument("--out",type=Path)
    args=p.parse_args()
    run=read_run(args.run,args.days)
    if args.equal:
        compare(run,read_run(args.equal,args.days),True)
        print("EQUAL",args.days,run["rng"])
    if args.out:
        started=perf_counter()
        args.out.mkdir(parents=True,exist_ok=True)
        aggregate(run,args.run,args.out,SHA)
        stats=audit_travel(run,args.out)
        stats["checker_seconds"]=perf_counter()-started
        (args.out/"sensitivity.json").write_text(json.dumps(stats,indent=2)+"\n")
        print("TRAVEL OK",round(stats["checker_seconds"],3))


if __name__=="__main__":
    main()
