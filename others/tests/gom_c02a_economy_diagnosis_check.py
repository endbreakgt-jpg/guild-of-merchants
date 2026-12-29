"""PR32 evidence from schema 19. No game code or save is mutated."""
import argparse
from collections import Counter, defaultdict, deque
from decimal import Decimal
from pathlib import Path
from statistics import median
import csv

import json

from time import perf_counter

from gom_c01b3ar2_purchase_check import compare, read_run, rows as trace_rows
from gom_c01b3c2r_recovery_check import recovery_audit
from gom_c01be52c1_private_check import final_day

EPS = 1e-6


def number(row, key):
    return float(row.get(key, "") or 0)


def csv_rows(path):
    with path.open(encoding="utf-8-sig", newline="") as handle:
        yield from csv.DictReader(handle)


def optional_rows(trace, table):
    if (trace/(table+".csv")).exists():
        yield from trace_rows(trace,table)


def emit(path, data):
    fields = list(dict.fromkeys(field for row in data for field in row))
    with path.open("w", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields, lineterminator="\n")
        writer.writeheader()
        for row in data:
            writer.writerow({k: round(v, 8) if isinstance(v, float) else v for k, v in row.items()})


def longest(points, predicate):
    longest_streak = streak = episodes = recoveries = 0
    for point in points:
        if predicate(point):
            episodes += not streak
            streak += 1
            longest_streak = max(longest_streak, streak)
        elif streak:
            recoveries += 1
            streak = 0
    return longest_streak, episodes, recoveries


def accounts(trace, run):
    records = defaultdict(list)
    for r in trace_rows(trace, "finance_accounts_daily"):
        if r["type"] in ("npc", "city_private") or (r["type"] == "city_public" and r["subaccount"] == "funds"):
            records[r["type"],r["id"]].append(r)
    output = {}
    for key, days in records.items():
        assert len(days) == run["days"], key
        zeros, episodes, recoveries = longest(days,lambda r: number(r,"closing") <= EPS)
        incurred = sum(number(r,"out") for r in days)
        out90 = sum(number(r,"out") for r in days[-90:])
        output[key] = dict(opening=number(days[0],"opening"), ending=number(days[-1],"closing"),
            lowest_intraday=min(number(r,"min_intraday") for r in days),
            minimum_daily_close=min(number(r,"closing") for r in days),
            zero_days=sum(number(r,"closing") <= EPS for r in days),
            zero_intraday_days=sum(number(r,"min_intraday") <= EPS for r in days),
            zero_streak_max=zeros, zero_episodes=episodes, zero_recoveries=recoveries,
            income=sum(number(r,"in") for r in days), expense=incurred,
            expense_runrate_7d=out90/min(90,len(days))*7, expense_runrate_30d=out90/min(90,len(days))*30)
    for city,funds in run["opening"]["cities"].items():
        assert abs(output["city_private",city]["opening"]-funds) < EPS
    return output, records


def actor_finances(trace, run):
    actors = defaultdict(Counter)
    transfers = defaultdict(Counter)
    purchase_lots = defaultdict(deque)
    purchase_cost = Counter()
    revenues = Counter()
    capacity_paid = defaultdict(Counter)
    recoveries = {(row["day"],row["npc"]) for row in trace_rows(trace,"relay_recovery") if row["event"] == "depart"}
    empty = {(row["day"],row["npc_id"]) for row in trace_rows(trace,"npc_empty_moves") if row["phase"] == "depart"}
    covered = defaultdict(Counter)
    for row in trace_rows(trace, "finance_transactions"):
        if row["kind"] not in ("actual","boundary"):
            continue
        amount = float(row["amount"])
        reason = row["reason"]
        day = final_day(row)
        for col, sign in (("from",-1),("to",1)):
            kind = row[col+"_type"]
            ident = row[col+"_id"]
            if kind in ("npc","city_private","city_public"):
                transfers[kind,ident][reason] += sign*amount
        if row["from_type"] == "npc":
            actor = row["from_id"]
            key = (actor,row["pid"])
            if reason == "market_purchase":
                qty = number(row,"qty")
                if qty:
                    purchase_lots[key].append([qty,amount/qty])
                    purchase_cost[actor] += amount
            if reason.startswith("carrier_travel"):
                move = str(day),actor
                group = "recovery" if move in recoveries else "empty" if move in empty else "loaded"
                capacity_paid[actor][group] += amount
        if row["to_type"] == "npc" and reason == "market_sale":
            actor = row["to_id"]
            qty = number(row,"qty")
            revenues[actor] += amount
            lots = purchase_lots[actor,row["pid"]]
            while qty > EPS and lots:
                matched = min(qty,lots[0][0])
                covered[actor]["realized_cost"] += matched*lots[0][1]
                lots[0][0] -= matched
                qty -= matched
                if lots[0][0] <= EPS:
                    lots.popleft()
            covered[actor]["sale_qty_unmatched"] += qty
    for row in trace_rows(trace,"finance_npc_recirculation_daily"):
        actor = row["npc_id"]
        if row["kind"] in ("empty","mixed","commission"):
            actors[actor]["travel_waived"] += number(row,"waived")
            actors[actor]["travel_quote"] += number(row,"quoted_cost")
    for row in trace_rows(trace,"npc_trades"):
        actor = row["npc_id"]
        if row["phase"] in ("arrive","retry"):
            actors[actor]["sale_tax"] += number(row,"sale_tax")
            actors[actor]["sale_gross"] += number(row,"sale_gross")
        if row["status"] == "complete":
            actors[actor]["closed_trades"] += 1
    for row in trace_rows(trace,"npc_daily"):
        actor = row["npc_id"]
        c = actors[actor]
        c["departures"] += row["departed"] == "true"
        c["stationary_zero_days"] += row["enroute"] == "false" and number(row,"cash") <= EPS
    for row in trace_rows(trace,"finance_npc_unsold_daily"):
        actors[row["npc_id"]]["unsold_observations"] += 1
    for row in trace_rows(trace,"mixed_movements"):
        if row["phase"] == "depart":
            v = actors[row["npc"]]
            v["loaded_movements"] += 1
            v["loaded_used"] += number(row,"capacity_used")
            v["loaded_capacity"] += number(row,"npc_capacity")
            v["capacity_days_used"] += (number(row,"arrival")-number(row,"departure"))*number(row,"capacity_used")
    for day,actor in empty:
        actors[actor]["empty_moves"] += 1
        actors[actor]["recovery_moves"] += (day,actor) in recoveries
    for row in trace_rows(trace,"mixed_jobs"):
        if row["phase"] == "delivered":
            actors[row["npc"]]["final_delivery_jobs"] += 1
            actors[row["npc"]]["final_delivery_qty"] += number(row,"qty")
    for row in trace_rows(trace,"relay_custody"):
        if row["phase"] == "unload":
            actors[row["npc"]]["first_leg_completions"] += 1

    for actor, identity in run["opening"]["npcs"].items():
        v = dict(actors[actor])
        actors[actor] = v
        b = transfers["npc",actor]
        cost = covered[actor]["realized_cost"]
        ending = run["ending"]["npcs"][actor]
        v.update(role=identity["role"],home=identity["home_province"],end_city=ending["city"],
                 end_cargo_units=sum(ending["cargo"].values()),
                 revenue_net_tax=revenues[actor],purchase_cash=purchase_cost[actor],
                 fifo_cost_realized=cost,unsold_cost=sum(q*c for (n,_),lots in purchase_lots.items() if n == actor for q,c in lots),
                 sale_qty_unmatched=covered[actor]["sale_qty_unmatched"],
                 actual_rewards=b["commission_reward_pay"],actual_travel_loaded=capacity_paid[actor]["loaded"],
                 actual_travel_empty_other=capacity_paid[actor]["empty"],actual_travel_recovery=capacity_paid[actor]["recovery"],
                 actual_travel_profit=-sum(v for k,v in b.items() if k.startswith("npc_travel")),
                 stay_paid=-b["npc_stay_service"],extra_paid=-b["npc_extra_service"])
        v["travel_g"] = sum(v[field] for field in ("actual_travel_loaded","actual_travel_empty_other",
            "actual_travel_recovery","actual_travel_profit"))
        v["net_after_travel_before_overhead"] = v["actual_rewards"]+v["revenue_net_tax"]-v["purchase_cash"]-v["travel_g"]
        v["other_net"] = sum(b.values())-v["net_after_travel_before_overhead"]+v["stay_paid"]+v["extra_paid"]
        v["realized_goods_margin"] = v["revenue_net_tax"]-v["fifo_cost_realized"]
        v["trace_net"] = sum(b.values())
        if identity["role"] == "profit":
            remaining = sum(q for (n,_),lots in purchase_lots.items() if n == actor for q,_cost in lots)
            assert abs(remaining-v["end_cargo_units"]) < EPS and v["sale_qty_unmatched"] <= EPS, (actor,remaining,v)
        assert abs(identity["cash"]+v["trace_net"]-ending["cash"]) < EPS, actor
    return actors, transfers


def stocks(trace, end):
    cities = defaultdict(Counter)
    products = defaultdict(Counter)
    pairs = defaultdict(Counter)
    periods = defaultdict(Counter)
    keys = ("household_demand","household_consumed","unregistered_demand","industry_input",
            "industry_required_full","industry_output","base_produced","release","water_in","water_out",
            "npc_in","npc_out","external_import","external_export","unmet","backlog_added",
            "backlog_absorbed","deferred_repaid","deferred_discarded","decay_loss")
    for r in trace_rows(trace,"city_product_flows_daily"):
        cid,pid,day = r["city_id"],r["pid"],int(r["day"])
        flow = {k:number(r,k) for k in keys}
        flow["registered_days"] = int(r["registered"] == "true")
        flow["registered_stockout_days"] = int(r["registered"] == "true" and number(r,"closing_market") < 1)
        flow["market_quantity_days"] = number(r,"closing_market")
        if day == end:
            flow["ending_stock"] = number(r,"closing_market")
            flow["ending_backlog"] = number(r,"closing_backlog")
        cities[cid].update(flow)
        products[pid].update(flow)
        pairs[cid,pid].update(flow)
        for length in (30,90):
            periods[length,(day-121)//length].update(flow)
    return cities,products,pairs,periods


def other_tables(trace, end, days):
    workshops, inputs, external, warehouses, wishes, freight, water, denials, middle = (
        defaultdict(Counter) for _ in range(9))
    throughput = defaultdict(Counter)
    overstock = {}
    for r in trace_rows(trace,"industry_daily"):
        dest = workshops[r["city_id"],r["industry_id"],r["out_pid"]]
        dest.update({k:number(r,k) for k in ("actual_out","desired_out","utilization")})
        dest["days"] += 1
        dest["zero_out_days"] += number(r,"actual_out") < EPS
    for r in trace_rows(trace,"industry_inputs"):
        dest = inputs[r["city_id"],r["industry_id"],r["pid"]]
        dest.update({k:number(r,k) for k in ("required_at_full","consumed","shortage_at_full")})
        dest["short_days"] += number(r,"shortage_at_full") > EPS
        dest["binding_days"] += r["limiting_input"] == "true"
        previous = dest["last_short_day"]
        if number(r,"shortage_at_full") > EPS:
            d = int(r["day"])
            dest["current_short"] = dest["current_short"]+1 if previous == d-1 else 1
            dest["longest_short"] = max(dest["current_short"],dest["longest_short"])
            dest["last_short_day"] = d
    for r in trace_rows(trace,"external_trade_daily"):
        dest = external[r["market_id"],r["city_id"],r["pid"],r["direction"]]
        dest.update({k:number(r,k) for k in ("requested","executed","value_ref","capacity_used")})
        dest["short_observations"] += number(r,"requested") > number(r,"executed")
    for r in trace_rows(trace,"warehouse_daily"):
        dest = warehouses[r["city"]]
        dest["capacity"] = number(r,"capacity")
        dest["occupied_slot_days"] += number(r,"used")
        dest["reserved_slot_days"] += number(r,"reserved")
        dest["occupied_days"] += number(r,"used") > 0
        dest["reserved_days"] += number(r,"reserved") > 0
        dest["max_combined"] = max(dest["max_combined"],number(r,"reserved")+number(r,"used"))
        if int(r["day"]) == end:
            dest["end_used"] = number(r,"used")
            dest["end_reserved"] = number(r,"reserved")
    for r in trace_rows(trace,"warehouse_events"):
        dest=warehouses[r["city"]]
        dest[r["event"]+"_events"] += 1
        dest["refund"] += number(r,"refund")
        dest["max_entry_arrears"] = max(dest["max_entry_arrears"],number(r,"unpaid"))
    for r in trace_rows(trace,"warehouse_rejections"):
        denials["warehouse",r["operation"],r["reason"]]["events"] += 1
    for r in trace_rows(trace,"npc_rejections"):
        denials["npc",r["npc_id"],r["stage"]+":"+r["reason"]]["events"] += number(r,"count")
    for r in trace_rows(trace,"finance_finite_limits"):
        dest=denials["finance",r["city_id"],r["activity"]+":"+r["reason"]]
        dest["events"] += 1
        dest["requested"] += number(r,"requested")
        dest["not_executed"] += number(r,"requested")-number(r,"executed")
    allocations = Counter()
    accepted = {}
    for r in trace_rows(trace,"mixed_jobs"):
        if r["phase"] == "accepted":
            accepted[r["job_id"]]=(r["reward_city"],r["origin"])
            for side in ("buy","sell"):
                if r[side+"_id"]:
                    allocations[r["day"],r[side+"_id"]] += min(number(r,"qty"),number(r,side+"_before"))
    for r in trace_rows(trace,"orders_daily"):
        dest = wishes[r["city"],r["product"],r["side"]]
        if r["event"].lower() in ("cancelled","canceled"):
            continue
        desired = number(r,"desired")
        dest["desired_qty_days"] += desired
        allocated = allocations[r["day"],r["id"]]
        assert allocated <= desired + EPS, r
        dest["allocated_qty"] += allocated
        dest["unassigned_qty_days"] += desired-allocated
        dest["adjacent_single_quote_qty_days"] += number(r,"adjacent_qty")
        dest["remote_single_quote_qty_days"] += number(r,"remote_qty")
        dest["observations"] += 1
        dest["funds_blocks_sum"] += number(r,"funds_blocks")
        dest["route_blocks_sum"] += number(r,"route_blocks")
        dest["unregistered_days"] += r["registered"] == "0"
    for r in trace_rows(trace,"mixed_jobs"):
        city = r["reward_city"]
        dest = freight[city,r["origin"]]
        phase = r["phase"]
        if phase in ("accepted","delivered"):
            dest[phase+"_jobs"] += 1
            dest[phase+"_qty"] += number(r,"qty")
        if phase == "accepted":
            dest["reward_committed"] += number(r,"reward")
    for r in trace_rows(trace,"finance_transactions"):
        if r["kind"] == "actual" and r["reason"] == "commission_reward_pay":
            key = accepted.get(r["related_id"].removeprefix("job:"))
            if key:
                freight[key]["reward_paid"] += number(r,"amount")
    for r in trace_rows(trace,"water_shipments"):
        dest = water[r["route_id"],r["src"],r["dst"],r["pid"]]
        dest.update({k:number(r,k) for k in ("shipped","received","lost")})
    for r in optional_rows(trace,"logistics_demand_daily"):
        if int(r["day"]) == end:
            middle[r["city_id"],r["pid"]].update({k:number(r,k) for k in
                ("incoming_confirmed","incoming_provisional","additional_need","exportable_surplus")})
    for r in optional_rows(trace,"product_daily"):
        if int(r["day"]) == end:
            middle[r["city_id"],r["pid"]].update(dict(ending_mid=number(r,"mid"),ending_ask=number(r,"ask"),ending_bid=number(r,"bid"),
                ending_target_eff=number(r,"target_eff")))
        if number(r,"target_eff") > 0 and number(r,"qty") > 2*number(r,"target_eff"):
            key=(r["city_id"],r["pid"])
            day=int(r["day"])
            prior,length=overstock.get(key,(-1,0))
            length=length+1 if day==prior+1 else 1
            overstock[key]=(day,length)
            throughput[key]["above_double_target_days"] += 1
            throughput[key]["longest_above_double_target"] = max(length,throughput[key]["longest_above_double_target"])
    for r in csv_rows(Path("data/warehouses.csv")):
        warehouses[r["city_id"]]["capacity"] = number(r,"capacity")
    for city,c in warehouses.items():
        c["mean_occupied"] = c["occupied_slot_days"]/days
        c["mean_reserved"] = c["reserved_slot_days"]/days
    return workshops,inputs,external,warehouses,wishes,freight,water,denials,middle,throughput


def market_opportunities(run_path, out):
    path = Path(str(run_path)+".opportunities.csv")
    if not path.exists():
        return
    scopes = defaultdict(list)
    lanes = defaultdict(Counter)
    for r in csv_rows(path):
        profit = number(r,"profit")
        assert abs(profit-(number(r,"arriving_qty")*number(r,"bid")*(1-number(r,"tax_rate"))
                           -number(r,"qty")*number(r,"ask")-number(r,"travel"))) < EPS, r
        scopes[r["day"],"all"].append(r)
        if r["scope"] == "pilton":
            scopes[r["day"],"pilton"].append(r)
        lane = lanes[r["source"],r["destination"],r["product"]]
        lane["samples_feasible"] += 1
        lane["samples_positive"] += profit > EPS
        lane["max_profit_day"] = max(lane.get("max_profit_day",float("-inf")), number(r,"profit_day"))
    summaries = []
    best = []
    for (day,scope), observations in sorted(scopes.items()):
        good = [r for r in observations if number(r,"profit") > EPS]
        good.sort(key=lambda r: (-number(r,"profit_day"),r["source"],r["destination"],r["product"]))
        summaries.append(dict(day=day,scope=scope,feasible=len(observations),positive=len(good),
                              positive_routes=len({(r["source"],r["destination"]) for r in good}),
                              median_positive_profit_day=median([number(r,"profit_day") for r in good]) if good else 0))
        best.extend(dict(observed_scope=scope,rank=i+1,**r) for i,r in enumerate(good[:5]))
    emit(out/"opportunity_days.csv",summaries)
    emit(out/"opportunity_top.csv",best)
    emit(out/"opportunity_recurrence.csv",[
        dict(source=a,destination=b,product=p,**v) for (a,b,p),v in sorted(lanes.items()) if v["samples_positive"]])


def aggregate(run, run_path, out, sha, schema=19):
    started = perf_counter()
    trace = Path(run["trace"])
    meta = json.loads((trace/"session.txt").read_text())
    assert meta["sha"] == sha and meta["schema_version"] == schema
    output = recovery_audit(run)
    output["audit_elapsed_s"] = perf_counter()-started
    last = run["end_day"]
    report, account_daily = accounts(trace,run)
    actors, transfers = actor_finances(trace,run)
    for npc,v in actors.items():
        account = report["npc",npc]
        assert abs(account["ending"]-account["opening"]-v["trace_net"]) < EPS, npc
    cities,products,pairs,periods = stocks(trace,last)
    world_series = list(trace_rows(trace,"finance_world_daily"))
    world_periods=[]
    for length in (30,90):
        for i in range(0,len(world_series),length):
            period = world_series[i:i+length]
            get = lambda r,k: Decimal(r[k])
            totals = {k:str(sum(get(r,k) for r in period)) for k in ("boundary_in","boundary_out","external_in","external_out")}
            totals.update(opening=period[0]["opening"],ending=period[-1]["closing"],
                          lowest_close=str(min(get(r,"closing") for r in period)),
                          private_ending=period[-1]["private_position"],escrow_ending=period[-1]["escrow"],
                          storage_escrow_ending=period[-1]["storage_escrow"],private_debt_ending=period[-1]["private_debt"],
                          change=str(get(period[-1],"closing")-get(period[0],"opening")))
            world_periods.append(dict(bucket=length,first_day=period[0]["day"],last_day=period[-1]["day"],**totals))
    workshops,inputs,external,warehouses,wishes,freight,water,denials,middle,throughput = other_tables(trace,last,run["days"])
    ordered = lambda d: sorted(d.items())
    emit(out/"world_timeseries.csv",world_periods)
    emit(out/"npc.csv",[dict(npc_id=n,**report["npc",n],**v) for n,v in ordered(actors)])
    emit(out/"city_accounts.csv",[
        dict(account=k,city_id=c,**data,
             external_net=sum(n for reason,n in transfers[k,c].items() if reason.startswith("external_")))
             for (k,c),data in ordered(report) if k != "npc"])
    emit(out/"account_activity.csv",[dict(account=t,id=c,reason=k,net_g=v) for (t,c),g in ordered(transfers) for k,v in ordered(g)])
    city_series = []
    npc_series = []
    for (kind,city),daily in ordered(account_daily):
        series = npc_series if kind == "npc" else city_series
        for length in (30,90):
            for i in range(0,len(daily),length):
                period=daily[i:i+length]
                series.append(dict(kind=kind,id=city,bucket=length,first_day=period[0]["day"],last_day=period[-1]["day"],
                                        opening=number(period[0],"opening"),ending=number(period[-1],"closing"),
                                        min_intraday=min(number(p,"min_intraday") for p in period)))
    emit(out/"city_cash_periods.csv",city_series)
    emit(out/"npc_cash_periods.csv",npc_series)
    emit(out/"city.csv",[dict(city_id=c,**data) for c,data in ordered(cities)])
    defs = {r["product_id"]:r for r in csv_rows(Path("data/products.csv"))}
    emit(out/"product.csv",[dict(pid=p,category=defs[p]["category"],**data) for p,data in ordered(products)])
    emit(out/"market_local.csv",[dict(city_id=c,pid=p,**data,**middle[c,p],**throughput[c,p]) for (c,p),data in ordered(pairs)])
    emit(out/"industry.csv",[dict(city_id=c,industry=i,output=p,**d) for (c,i,p),d in ordered(workshops)])
    emit(out/"industry_input.csv",[dict(city_id=c,industry=i,pid=p,**d) for (c,i,p),d in ordered(inputs)])
    actual_border = Counter()
    warehouse_receipts = Counter()
    for row in trace_rows(trace,"finance_transactions"):
        reason = row["reason"]
        if row["kind"] == "boundary" and reason in ("external_import","external_export"):
            direction = reason.removeprefix("external_")
            counterpart = row["from_id"] if direction == "export" else row["to_id"]
            actual_border[counterpart,row["city_id"],row["pid"],direction] += number(row,"amount")
        if row["kind"] == "actual" and reason in ("warehouse_daily_paid","warehouse_extend_paid"):
            warehouse_receipts[row["to_id"]] += number(row,"amount")
    for key,value in actual_border.items():
        assert key in external and abs(external[key]["value_ref"]-value) < EPS, (key,external[key],value)
    emit(out/"external.csv",[dict(market=m,city_id=c,pid=p,direction=s,**d,
        actual_cash=actual_border[m,c,p,s]) for (m,c,p,s),d in ordered(external)])
    emit(out/"warehouse.csv",[dict(city_id=c,**d,end_arrears=sum(float(x["unpaid"]) for x in run["warehouse"]["entries"].values()
                   if x["city"] == c),fee_income=warehouse_receipts[c]) for c,d in ordered(warehouses)])
    emit(out/"order_quotes.csv",[dict(city_id=c,pid=p,side=s,**d) for (c,p,s),d in ordered(wishes)])
    emit(out/"logistics.csv",[dict(reward_city=c,origin=o,**d) for (c,o),d in ordered(freight)])
    emit(out/"water.csv",[dict(route=r,source=a,destination=b,pid=p,**d) for (r,a,b,p),d in ordered(water)])
    emit(out/"denials.csv",[dict(scope=t,id=k,reason=r,**d) for (t,k,r),d in ordered(denials)])
    emit(out/"supply_periods.csv",[dict(bucket=length,first_day=121+p*length,last_day=min(last,120+(p+1)*length),**d) for (length,p),d in ordered(periods)])
    emit(out/"relay_routes.csv",output["paths"])
    emit(out/"relay_wait_reasons.csv",[dict(reason=reason,job_days=count) for reason,count in output.get("stored_job_days_by_reason",{}).items()])
    market_opportunities(run_path,out)
    (out/"audit.json").write_text(json.dumps(output,indent=2,default=str)+"\n")
    (out/"session.json").write_text(json.dumps({k:v for k,v in meta.items() if k not in ("session_id","start_time","end_time")},
                                               indent=2,ensure_ascii=False)+"\n")
    print("OK",round(perf_counter()-started,3),run["days"],run["rng"])


def main():
    p=argparse.ArgumentParser()
    p.add_argument("run",type=Path)
    p.add_argument("days",type=int)
    p.add_argument("--equal",type=Path)
    p.add_argument("--out",type=Path)
    p.add_argument("--sha",default="77aec9c1663eb62f57cf4c4ae20cd7984de26d25")
    args=p.parse_args()
    run=read_run(args.run,args.days)
    if args.equal:
        compare(run,read_run(args.equal,args.days),True)
        print("EQUAL",args.days,run["rng"])
    if args.out:
        args.out.mkdir(parents=True,exist_ok=True)
        aggregate(run,args.run,args.out,args.sha)


if __name__ == "__main__":
    main()
