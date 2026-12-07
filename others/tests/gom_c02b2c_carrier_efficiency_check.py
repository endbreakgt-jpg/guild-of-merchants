"""Reconcile commercial movements, consolidation holds and economic ledgers."""
import argparse
from collections import Counter, defaultdict
from concurrent.futures import ProcessPoolExecutor
from hashlib import sha256
import json
from pathlib import Path
from time import perf_counter

from gom_c01b3ar2_purchase_check import compare, rows
from gom_c02a_economy_diagnosis_check import aggregate, csv_rows, emit, number
from gom_c02b1_logistics_sensitivity_check import audit_travel, near
from gom_c02b2b_carrier_search_check import check_state, load, periods, trace_episodes

BASE = "fdb4d7ea00d051b1fd748ebe9616e48af7b0d12b"
PREVIOUS = Path("others/tests/gom_c02b2b_carrier_search")
MODES = ("off", "profit_v1", "wait_v1", "combined_v1")
WAIT = MODES[2:]
PROFIT = (MODES[1], MODES[3])


def work_ids(row):
    return {r for r in row["orders"].split() if r}


def review_run(run, input_dir, name, result):
    trace = Path(run["trace"])
    mode = run["carrier_efficiency_mode"]
    journeys, empty, loaded, searches, creates, clears = trace_episodes(run)
    check_state(input_dir,name,run,empty,loaded,searches,creates,clears)
    compact = defaultdict(list)
    periods(run,trace,journeys,searches,compact,empty,loaded)
    appointments = defaultdict(list)
    open_book = defaultdict(dict)
    for row in rows(trace,"orders_daily"):
        if row["event"] != "CANCELLED":
            open_book[int(row["day"])][row["id"]] = row

    products = {r["product_id"]:r for r in csv_rows(Path("data/products.csv"))}
    priority = defaultdict(Counter)
    capacities = Counter()
    deliveries_by_product = defaultdict(Counter)
    accepted = {}
    for row in rows(trace,"mixed_jobs"):
        day = int(row["day"])
        if row["phase"] == "accepted":
            key = day,row["npc"]
            origin = row["buy_id"] if row["origin"] == "purchase" else row["sell_id"]
            appointments[origin].append((day,row["npc"],row["job_id"]))
            accepted[row["job_id"]] = row
        if row["phase"] != "delivered":
            continue
        original = accepted[row["job_id"]]
        ticket = open_book[int(original["day"])].get(original["buy_id"],{})
        definition = products[row["pid"]]
        is_perishable = number(definition,"decay_rate") > 0 or definition["category"] in ("fish","meat","food")
        flags = {"all":True,"perishable":is_perishable,
                 "household_order": "household" in ticket.get("reasons","").split("+"),
                 "industry_order": "industry" in ticket.get("reasons","").split("+"),
                 "aged_buy": bool(ticket and int(original["day"])-int(ticket["created"]) >= 7)}
        capacities[day] += int(row["capacity_used"])
        by_product = deliveries_by_product[(day-121)//90,row["pid"]]
        by_product["units"] += int(row["qty"])
        by_product["slots"] += int(row["capacity_used"])
        by_product["perishable_or_aged_buy_units"] += int(row["qty"]) * int(is_perishable or flags["aged_buy"])
        for flag, eligible in flags.items():
            if eligible:
                tally = priority[(day-121)//90,row["destination"],flag]
                tally["jobs"] += 1
                tally["units"] += int(row["qty"])
                tally["slots"] += int(row["capacity_used"])
                tally["accept_to_delivery_days_sum"] += day-int(original["day"])
                if ticket:
                    tally["buy_order_age_days_sum"] += int(original["day"])-int(ticket["created"])
                    tally["buy_order_age_samples"] += 1
    compact["priority"].extend(dict(start=121+90*i,end=min(run["end_day"],210+90*i),city=c,category=f,**x)
                               for (i,c,f),x in sorted(priority.items()))

    compact["product_delivery"].extend(dict(start=121+90*i,end=min(run["end_day"],210+90*i),product=pid,**x)
                                       for (i,pid),x in sorted(deliveries_by_product.items()))

    counts = Counter()
    for row in rows(trace,"carrier_efficiency_plans"):
        costs = sum(number(row,k) for k in ("loaded_quote","empty_quote","stay_quote"))
        reward = number(row,"reward")
        multiplier=1+0.5*max(-1,min(1,(reward-costs)/max(reward,costs,1))) if mode in PROFIT else 1
        near(number(row,"factor"),multiplier,row)
        near(number(row,"score"),number(row,"base_score")*multiplier,row)
        if int(row["empty_days"]) == 0:
            near(number(row,"empty_quote"),0,row)
            near(number(row,"stay_quote"),0,row)
        if number(row,"stay_quote") > 0:
            near(number(row,"stay_quote"),run["trial_values"]["stay"],row)
        counts["quotes"] += 1
        counts["changed_destination"] += row["destination"] != row["old_destination"]
        counts["negative_quotes"] += reward < costs
        counts["two_edge_stay_quotes"] += number(row,"stay_quote") > 0
    compact["score_audit"].append(dict(**counts))

    events = defaultdict(list)
    holds = defaultdict(list)
    for row in rows(trace,"carrier_efficiency_wait"):
        day = int(row["day"])
        key = day,row["npc"]
        events[key].append(row)
        if row["event"] == "hold":
            assert mode in WAIT and 1 <= int(row["slots"]) <= 5 and float(row["margin"]) < 0
            assert not row["guards"] and key not in empty and key not in loaded and key not in searches
            assert all(id in open_book[day] for id in work_ids(row))
            holds[row["npc"],int(row["first_day"])].append(row)
        for flag in row["guards"].split("|") or [""]:
            compact["wait_flags"].append(dict(day=day,npc=row["npc"],event=row["event"],city=row["city"],detail=flag))

    close = [json.loads(line) for line in (input_dir/(name+".json.search.jsonl")).open()]
    for row in close:
        day = row["day"]
        actor = {r["id"]:r for r in row["actors"]}
        for npc, w in row["efficiency"].items():
            assert mode in WAIT and not actor[npc]["enroute"] and not actor[npc]["job_kind"]
            assert actor[npc]["city"] == w["city"] and npc not in row["state"]["intents"]
            if w["last_day"] == day:
                assert npc not in row["state"]["waits"]
            recorded = [r for r in holds[npc,w["first_day"]] if int(r["day"]) <= day]
            assert len(recorded) == w["count"] and int(recorded[-1]["day"]) == w["last_day"]
    stay_paid = {(int(r["day"]),r["npc_id"]):number(r,"paid") for r in rows(trace,"finance_npc_recirculation_daily")
                 if r["kind"] == "npc_stay_service"}
    for (npc,first), choices in sorted(holds.items()):
        assert len(choices) in (1,2) and [int(r["count"]) for r in choices] == list(range(1,len(choices)+1))
        assert all(int(r["day"])-first <= 1 for r in choices)
        last = int(choices[-1]["day"])
        encountered = set()
        end = run["end_day"]
        out = "continuing"
        for day in range(last,end+1):
            transitions = [r["event"] for r in events[day,npc] if r["event"] != "hold"]
            encountered.update(transitions)
            if "departure" in transitions:
                end = day
                out = "loaded" if (day,npc) in loaded else "empty"
                break
        ids = set().union(*(work_ids(r) for r in choices))
        competing = {(day,actor,id) for i in ids for day,actor,id in appointments[i]
                     if actor != npc and first <= day <= end}
        same_order = out == "loaded" and any(d == end and actor == npc for i in ids for d,actor,_ in appointments[i])
        increased_mix = same_order and number(loaded[end,npc],"jobs") > len(choices[0]["products"].split())
        compact["wait_episode"].append(dict(npc=npc,city=choices[0]["city"],start=first,
            last_hold=last,end=end,holds=len(choices),outcome=out,right_censored=int(out=="continuing"),
            initial_slots=choices[0]["slots"],later_slots=number(loaded.get((end,npc),{}),"capacity_used"),
            capacity_improved=int(number(loaded.get((end,npc),{}),"capacity_used")>int(choices[0]["slots"])),
            observed_events=" ".join(sorted(encountered)),
            other_npc_jobs_on_quoted_orders=len(competing),same_order_loaded=int(same_order),
            extra_products_with_same_order=int(increased_mix),
            stay_paid_during_hold_days=sum(stay_paid.get((int(r["day"]),npc),0) for r in choices),
            orders=" ".join(sorted(ids))))
    flags = Counter((r["event"],r["detail"].split(":")[-1]) for r in compact.pop("wait_flags",[]))
    compact["wait_reasons"].extend(dict(event=e,reason=f,count=n) for (e,f),n in sorted(flags.items()))
    for r in compact["checkpoints"]:
        slots = sum(n for day,n in capacities.items() if day <= r["day"])
        r["delivered_slots"] = slots
        r["travel_quote"] = r["travel_paid"] + r["travel_waived"]
        for field in ("travel_quote","travel_paid","travel_waived","stay_paid","actual_reward"):
            for col,denom in (("unit",r["delivered"]),("slot",slots)):
                r[field+"_per_"+col] = r[field]/denom if denom else "NA"
    for group, records in compact.items():
        result[group].extend(dict(run=name,**r) for r in records)


def live_priority(run):
    trace = Path(run["trace"])
    jobs = {(r["phase"],r["job_id"]):r for r in rows(trace,"mixed_jobs")}
    groups = defaultdict(Counter)
    for row in rows(trace,"carrier_efficiency_priority"):
        accepted = jobs["accepted",row["job"]]
        assert all(accepted[field] == row[field] for field in ("npc","source","destination","qty"))
        delivery = jobs.get(("delivered",row["job"]))
        tags = {g.split(":")[-1] for g in row["guards"].split("|")}
        for tag in {"any"} | tags:
            c = groups[row["destination"],tag]
            c["accepted_jobs"] += 1
            c["accepted_units"] += int(row["qty"])
            if delivery:
                c["delivered_jobs"] += 1
                c["delivered_units"] += int(delivery["qty"])
                c["delivery_days_sum"] += int(delivery["day"])-int(row["day"])
            else:
                c["right_censored_jobs"] += 1
    return [dict(city=city,guard=tag,**values) for (city,tag),values in sorted(groups.items())]


def audit_case(args):
    input_dir,name,run = args
    started = perf_counter()
    raw = input_dir/(name+".json")
    intermediate = input_dir/("audit-"+name)
    intermediate.mkdir(exist_ok=True)
    aggregate(run,raw,intermediate,BASE,21)
    stats = audit_travel(run,intermediate)
    return stats,perf_counter()-started


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("input",type=Path)
    parser.add_argument("output",type=Path)
    parser.add_argument("extended",nargs="*",help="Additional runs, for example BP3long=720")
    args = parser.parse_args()
    out = args.output
    out.mkdir(parents=True,exist_ok=True)
    result = defaultdict(list)
    prior = {r["run"]:r for r in csv_rows(PREVIOUS/"conditions.csv")}
    for master in csv_rows(Path("others/tests/gom_c02b2a_carrier_diagnosis/masters.csv")):
        assert sha256(Path(master["path"]).read_bytes()).hexdigest() == master["sha256"],master
    for suffix in ("R1","R2","Relay"):
        a,b=(load(args.input,p+suffix,120) for p in ("old","new"))
        compare(a,b,True)
        result["regression"].append(dict(comparison=suffix,hashes=121,rng=b["rng"]))
    on = load(args.input,"traceReduced",120)
    for level in ("Full","Off"):
        compare(on,load(args.input,"trace"+level,120),True)
        result["regression"].append(dict(comparison="P3_reduced_vs_"+level,hashes=121,rng=on["rng"]))
    lengths = {f"{trial}P{i}":360 for trial in ("S0","B") for i in range(4)}
    lengths.update((name,int(days)) for name,days in (item.split("=") for item in args.extended))
    all_runs = {name:load(args.input,name,length) for name,length in lengths.items()}
    for name in ("S0P0","S0P2","BP0","BP3"):
        audit = args.input/(name+"priority.json")
        if audit.is_file():
            replay = load(args.input,name+"priority",120)
            assert all_runs[name]["rows"][:121] == replay["rows"]
            result["live_priority_120"].extend(dict(run=name,**r) for r in live_priority(replay))
    if (args.input/"traceFinal.json").is_file():
        compare(on,load(args.input,"traceFinal",120),True)
    if (args.input/"R0probe.json").is_file():
        probe = load(args.input,"R0probe",120)
        assert probe["carrier_efficiency_mode"] == "profit_v1" and probe["carrier_search_mode"] == "off"
        review_run(probe,args.input,"R0probe",result)
        intermediate = args.input/"audit-R0probe"
        intermediate.mkdir(exist_ok=True)
        aggregate(probe,args.input/"R0probe.json",intermediate,BASE,21)
        audit_travel(probe,intermediate)
        audit = json.loads((intermediate/"audit.json").read_text())
        result["residuals"].append(dict(run="R0probe",**{k:v for k,v in audit.items() if k.endswith("_error") and isinstance(v,str)}))
    assert all_runs["BP3"]["rows"][:121] == on["rows"]
    assert all_runs["BP0"]["rows"][:121] == load(args.input,"newR1",120)["rows"]
    for trial,old_name in (("S0","S0R1"),("B","BR1")):
        former = {r["run"]:r for r in csv_rows(Path("others/tests/gom_c02b2b_carrier_search/checkpoints.csv"))
                  if r["days"] == "360"}[old_name]
        result["prior_p0"].append(dict(trial=trial,prior_360_delivered=former["delivered"],prior_last90=former["last90"]))
    with ProcessPoolExecutor(max_workers=4) as pool:
        audits = list(pool.map(audit_case,((args.input,n,r) for n,r in all_runs.items())))
    for (name,run),(stats,audit_seconds) in zip(all_runs.items(),audits,strict=True):
        tick = perf_counter()
        mode = MODES[int(name.split("P")[-1][0])]
        assert run["carrier_efficiency_mode"] == mode
        assert run["carrier_search_mode"] == ("range_v1" if name.endswith("R2") else "overlap_v1")
        if name.endswith("long") or name.endswith("xl"):
            first = all_runs[name.removesuffix("long").removesuffix("xl")]
            assert run["rows"][:361] == first["rows"]
            if name.endswith("xl") and name.removesuffix("xl")+"long" in all_runs:
                shorter = all_runs[name.removesuffix("xl")+"long"]
                assert run["rows"][:721] == shorter["rows"]
        intermediate=args.input/("audit-"+name)
        raw=args.input/(name+".json")
        result["comparison"].append(dict(stats,run=name,mode=mode,search=run["carrier_search_mode"]))
        audit=json.loads((intermediate/"audit.json").read_text())
        result["residuals"].append(dict(run=name,**{k:v for k,v in audit.items() if k.endswith("_error") and isinstance(v,str)}))
        for table in ("city_burden","city_accounts","npc","relay_wait_reasons","moves_margin"):
            result[table].extend(dict(run=name,**r) for r in csv_rows(intermediate/(table+".csv")))
        review_run(run,args.input,name,result)
        if name in ("BP0","S0P0"):
            former = next(r for r in result["prior_p0"] if r["trial"] == run["trial"])
            assert stats["delivered_qty"] == int(former["prior_360_delivered"])
            assert stats["last90_qty"] == int(former["prior_last90"])
        log=raw.with_suffix(".log").read_text().splitlines()[-1]
        result["conditions"].append(dict(run=name,base_sha=BASE,seed=run["seed"],start=120,end=run["end_day"],
            trace=run["tracking"],hashes=len(run["rows"]),rng=run["rng"],
            state=run["rows"][-1]["state"],orders=run["rows"][-1]["orders"],
            **dict(pair.split("=") for pair in log.split()),
            trace_bytes=sum(p.stat().st_size for p in Path(run["trace"]).iterdir()),checker_seconds=audit_seconds+perf_counter()-tick))
    for r in csv_rows(PREVIOUS/"checkpoints.csv"):
        if r["run"] in ("BR1","BR1long","S0R1","BR2"):
            result["prior_checkpoints"].append(r)
    for label in ("BR1","BR1long","S0R1"):
        result["prior_long"].append(dict(prior[label]))
    for table,data in result.items():
        if data:
            emit(out/(table+".csv"),data)


if __name__ == "__main__":
    main()
