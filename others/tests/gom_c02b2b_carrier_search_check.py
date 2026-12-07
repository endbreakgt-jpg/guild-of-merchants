"""Audit search, actual empty movements, their follow-up work, and finance."""
import argparse
from collections import Counter, defaultdict
import json
from hashlib import sha256
from pathlib import Path
import re
from time import perf_counter

from gom_c01b3ar2_purchase_check import compare, read_run, rows
from gom_c02a_economy_diagnosis_check import aggregate, csv_rows, emit, number
from gom_c01be52c1_private_check import final_day
from gom_c02b1_logistics_sensitivity_check import audit_travel, near
from gom_c02b2a_carrier_diagnosis_check import episodes, flag

BASE = "5938b5d050f3a71829f95d57da37c087b03c4b01"
OLD = Path("others/tests/gom_c02b2a_carrier_diagnosis")
LABELS = {"S0R0long":("S0","off"),"BR0long":("B","off"),
          "S0R1":("S0","overlap_v1"),"BR1":("B","overlap_v1"),
          "S0R2":("S0","range_v1"),"BR2":("B","range_v1"),
          "BR3":("B","combined_v1"),"BR2full360":("B","range_v1")}
RANGES = ("range_v1","combined_v1")


def load(input_dir, name, days):
    path = input_dir/(name+".json")
    log = path.with_suffix(".log").read_text()
    known = ("ERROR: Resource file not found: res://ui/back/Worldmap.png",
             "ERROR: 1 resources still in use at exit")
    assert log.startswith("Godot Engine v4.3.stable.official.77dcf97d8")
    assert not re.search(r"SCRIPT ERROR|Assertion failed|Parse Error",log), name
    for line in log.splitlines():
        if line.startswith("ERROR:"):
            assert line.startswith(known), (name,line)
    return read_run(path,days)


def check_state(input_dir, name, run, movements, departures, selected, created, cleared):
    path = input_dir/(name+".json.search.jsonl")
    state = [json.loads(line) for line in path.open()]
    assert [r["day"] for r in state] == list(range(120,run["end_day"]+1))
    geography = {r["city_id"] for r in csv_rows(Path("data/cities.csv"))}
    intent_count = wait_count = 0
    previous = {"waits":{},"intents":{}}
    assignments = {}
    changes = defaultdict(list)
    for event in rows(Path(run["trace"]),"relay_recovery"):
        if event["event"] in ("assign","release"):
            changes[int(event["day"])].append(event)
    for row in state:
        day = row["day"]
        actor = {a["id"]:a for a in row["actors"]}
        for event in changes[day]:
            npc = event["npc"]
            if event["event"] == "assign":
                assert npc not in assignments
                assignments[npc] = event["job"]
            else:
                assert assignments.pop(npc) == event["job"]
        waits, intents = row["state"]["waits"], row["state"]["intents"]
        assert not assignments.keys() & (waits.keys() | intents.keys())
        if run["carrier_search_mode"] not in RANGES:
            assert not waits and not intents
        for npc, wait in waits.items():
            key = day,npc
            assert npc in actor and not actor[npc]["enroute"] and not actor[npc]["job_kind"]
            assert wait["last_day"] == day and wait["days"] > 0
            assert key not in movements and key not in departures and npc not in intents
            assert selected[key]["result"] != "depart" and int(selected[key]["wait"]) == wait["days"]
            assert wait["days"] == previous["waits"].get(npc,{}).get("days",0)+1
        for npc, intent in intents.items():
            assert len({intent["source"],intent["via"],intent["target"]}) == 3
            assert {intent["source"],intent["via"],intent["target"]} <= geography
            if npc not in previous["intents"]:
                assert (day,npc) in created and intent["first_day"] == day
                assert movements[day,npc]["dst"] == intent["via"]
            else:
                assert previous["intents"][npc] == intent
            if actor[npc]["enroute"]:
                assert actor[npc]["city"] == intent["source"]
                assert actor[npc]["destination"] == intent["via"] and actor[npc]["job_kind"] == "empty"
            else:
                assert actor[npc]["city"] == intent["via"] and not actor[npc]["job_kind"]
        for npc in previous["intents"].keys() - intents.keys():
            assert (day,npc) in cleared
        intent_count += len(intents)
        wait_count += len(waits)
        previous = row["state"]
    return wait_count,intent_count


def trace_episodes(run):
    trace = Path(run["trace"])
    empty = {(int(r["day"]),r["npc_id"]):r for r in rows(trace,"npc_empty_moves") if r["phase"] == "depart"}
    empty_arrivals = {(r["npc_id"],r["move_id"]):int(r["day"]) for r in rows(trace,"npc_empty_moves")
                      if r["phase"] == "arrive"}
    recovery = {(int(r["day"]),r["npc"]) for r in rows(trace,"relay_recovery") if r["event"] == "depart"}
    start = {(int(r["day"]),r["npc"]):r for r in rows(trace,"mixed_movements") if r["phase"] == "depart"}
    search = {(int(r["day"]),r["npc"]):r for r in rows(trace,"carrier_search")}
    states = list(rows(trace,"carrier_search_intents"))
    create = {(int(r["day"]),r["npc"]):r for r in states if r["event"] == "create"}
    clear = {(int(r["day"]),r["npc"]):r for r in states if r["event"] == "clear"}
    travel = {(int(r["day"]),r["npc_id"]):r for r in rows(trace,"finance_npc_recirculation_daily")
              if r["kind"] == "empty"}
    jobs = defaultdict(set)
    accepted = defaultdict(set)
    destinations = defaultdict(set)
    completed = {}
    job_pay = Counter()
    route_days = {}
    for row in csv_rows(Path("data/routes.csv")):
        route_days[row["from"],row["to"]] = route_days[row["to"],row["from"]] = int(row["days"])
    for row in rows(trace,"finance_transactions"):
        if row["kind"] == "actual" and row["reason"] == "commission_reward_pay":
            job_pay[row["related_id"].removeprefix("job:"),row["to_id"]] += number(row,"amount")
    for r in rows(trace,"mixed_jobs"):
        if r["phase"] in ("accepted","resumed"):
            jobs[r["movement_id"]].add(r["job_id"])
            destinations[r["movement_id"]].add(r["destination"])
        if r["phase"] == "accepted":
            accepted[r["movement_id"]].add(r["job_id"])
        if r["phase"] == "delivered":
            completed[r["job_id"]] = int(r["day"]),int(r["qty"])
    assert recovery <= empty.keys()
    assert empty.keys() == travel.keys()
    ordinary = empty.keys() - recovery
    if run["carrier_search_mode"] != "off":
        assert ordinary == {k for k,r in search.items() if r["result"] == "depart"}
    else:
        assert not search and not states
    for key in ordinary & search.keys():
        assert empty[key]["src"] == search[key]["city"] and empty[key]["dst"] == search[key]["via"]
    for key,r in create.items():
        assert key in ordinary and search[key]["via"] != search[key]["target"]
        assert int(search[key]["wait"]) >= 7 and search[key]["adjacent_candidates"] == "0"
        assert r["via"] == empty[key]["dst"] and r["target"] == search[key]["target"]
        assert (r["source"],r["target"]) not in route_days
        assert int(search[key]["eta"]) == route_days[r["source"],r["via"]] + route_days[r["via"],r["target"]] + 1
    for key,r in clear.items():
        if r["reason"] == "continue":
            assert key in ordinary and r["target"] == empty[key]["dst"]
            assert key[0] > empty_arrivals[r["npc"],empty[int(r["first_day"]),r["npc"]]["move_id"]]
    for r in rows(trace,"carrier_search_blocks"):
        count = int(r["count"])
        assert max(int(r["empty"]),int(r["intents"])) <= count <= int(r["empty"])+int(r["intents"])
        assert count >= (2 if run["carrier_search_mode"] in ("overlap_v1","combined_v1") else 1)

    inbound = defaultdict(list)
    for (depart,npc),r in empty.items():
        arrival = empty_arrivals.get((npc,r["move_id"]),run["end_day"]+1)
        inbound[r["dst"]].append((depart,arrival,npc))
    overlapping = {}
    for day,npc in ordinary:
        leg = empty[day,npc]
        # On the same simulation day, an earlier actor has already processed
        # arrival/departure, and a later actor has not. NPC IDs follow this run's roster.
        count = sum(other != npc and (depart,other)<(day,npc)<(arrival,other)
                    for depart,arrival,other in inbound[leg["dst"]])
        assert count < (2 if run["carrier_search_mode"] in ("overlap_v1","combined_v1") else 1)
        overlapping[day,npc] = count
    journeys = []
    by_actor = {}
    for key in sorted(set(empty) | set(start) | set(clear)):
        day,npc = key
        pending = by_actor.get(npc)
        transition = clear.get(key,{}).get("reason")
        if pending and pending["remote"] and transition and transition != "continue" and key not in start:
            pending.update(end=day,outcome="recovery" if key in recovery else transition)
            by_actor.pop(npc)
            pending = None
        if pending and key in start:
            movement = start[key]
            job_ids = jobs[movement["movement_id"]]
            assert job_ids, (key,movement)
            final = [completed[j] for j in job_ids if j in completed]
            outcome = "intended_origin" if movement["source"] == pending["target"] else "another_origin"
            if pending["remote"] and movement["source"] == pending["via"]:
                outcome = "intermediate_work"
            pending.update(end=day,outcome=outcome,loaded_origin=movement["source"],accepted=len(job_ids),
                movement_id=movement["movement_id"],jobs=" ".join(sorted(job_ids)),
                new_jobs=len(accepted[movement["movement_id"]]),
                resumed_jobs=len(job_ids-accepted[movement["movement_id"]]),
                matches_quoted_destination=int(pending["quoted_delivery"] in destinations[movement["movement_id"]]),
                first_delivery=min((d for d,_ in final),default=""),
                delivered_jobs=len(final),delivered_qty=sum(qty for _,qty in final),
                reward_received=sum(job_pay[j,npc] for j in job_ids),
                loaded_quote=number(movement,"travel_quote"),loaded_paid=number(movement,"travel_paid"))
            pending["net_route_paid_excludes_stay"] = pending["reward_received"]-pending["paid"]-pending["loaded_paid"]
            pending["net_route_quote_excludes_stay"] = pending["reward_received"]-pending["quoted"]-pending["loaded_quote"]
            by_actor.pop(npc)
        if key not in empty:
            continue
        if key in recovery:
            if npc in by_actor:
                by_actor.pop(npc).update(end=day,outcome="recovery")
            continue
        if not pending or transition != "continue":
            if npc in by_actor:
                by_actor[npc].update(end=day,outcome="new_empty_journey")
            quote = search.get(key,{})
            pending = {"npc":npc,"start":day,"city":empty[key]["src"],"via":empty[key]["dst"],
                "target":quote.get("target") or empty[key]["dst"],"remote":int(key in create),
                "quoted_delivery":quote.get("delivery",""),
                "overlapping_legs":0,"legs":0,"days":0,"quoted":0.0,"paid":0.0,"waived":0.0,"arrivals":0,"last_empty_arrival":"",
                "quoted_initial_reward":quote.get("reward",""),"quoted_initial_empty":quote.get("empty_quote",""),
                "quoted_initial_loaded":quote.get("loaded_quote","")}
            by_actor[npc] = pending
            journeys.append(pending)
        leg = empty[key]
        pending["legs"] += 1
        pending["overlapping_legs"] += int(overlapping[key]>0)
        if overlapping[key]>0:
            pending.setdefault("overlap_days",[]).append(day)
        pending["days"] += int(leg["days"])
        paid = travel[key]
        for source,dest in (("quoted_cost","quoted"),("paid","paid"),("waived","waived")):
            pending[dest] += number(paid,source)
        arrival = empty_arrivals.get((npc,leg["move_id"]),"")
        if arrival:
            pending["arrivals"] += 1
            pending["last_empty_arrival"] = arrival
    for pending in by_actor.values():
        pending.update(end=run["end_day"],outcome="right_censored")
    for j in journeys:
        j["accept_elapsed"] = j["end"]-j["start"] if j.get("accepted") else ""
        j["delivery_elapsed"] = j["first_delivery"]-j["start"] if j.get("first_delivery") else ""
        j["accept_after_arrival"] = j["end"]-j["last_empty_arrival"] if j.get("accepted") and j["last_empty_arrival"] else ""
        j["delivery_after_arrival"] = j["first_delivery"]-j["last_empty_arrival"] if j.get("first_delivery") and j["last_empty_arrival"] else ""
        j["accept_right_censored"] = int(j["outcome"] == "right_censored")
        j["delivery_right_censored"] = int(j.get("accepted",0) > j.get("delivered_jobs",0))
        near(j["quoted"],j["paid"]+j["waived"],j)
    return journeys,empty,start,search,create,clear


def quoted_order_sample(run):
    trace = Path(run["trace"])
    orders = {(int(r["day"]),r["id"]) for r in rows(trace,"orders_daily") if r["event"] != "CANCELLED"}
    sample = []
    for r in rows(trace,"carrier_search"):
        if "quoted_order_ids" not in r:
            return []
        quoted = r["quoted_order_ids"].split()
        assert bool(quoted) == bool(r["via"])
        assert all((int(r["day"]),order) in orders for order in quoted)
        if quoted and len(sample) < 16:
            sample.append({key:r[key] for key in ("day","npc","city","via","target","delivery",
                                                 "quoted_order_ids","result")})
    return sample


def periods(run, trace, journeys, search, destination, empty=None, loaded=None):
    days = run["days"]
    delivery = Counter()
    for r in rows(trace,"mixed_jobs"):
        if r["phase"] == "delivered":
            delivery[int(r["day"]),r["npc"]] += int(r["qty"])
    quote = defaultdict(Counter)
    for r in rows(trace,"finance_npc_recirculation_daily"):
        key = int(r["day"]),r["npc_id"]
        for field in ("quoted_cost","paid","waived"):
            quote[key][r["kind"],field] += number(r,field)
    rewards = Counter()
    for r in rows(trace,"finance_transactions"):
        if r["kind"] == "actual" and r["reason"] == "commission_reward_pay" and r["to_type"] == "npc":
            rewards[final_day(r),r["to_id"]] += number(r,"amount")
    daily = {(int(r["day"]),r["npc_id"]):r for r in rows(trace,"npc_daily") if r["role"]=="logistics"}
    fleet = sorted({npc for _,npc in daily})
    assert len(fleet) == 6
    spans = [(121,210),(391,480),(661,750),(751,840),(1471,1560)]
    for n in fleet:
        states = [(day,r["city_id"] if not flag(r,"enroute") and not flag(r,"departed") else "")
                  for (day,npc),r in sorted(daily.items()) if npc == n]
        for a,b,city,right_censored in episodes(states):
            if b-a+1 >= 7:
                destination["waiting"].append(dict(npc=n,city=city,start=a,end=b,days=b-a+1,
                                                    right_censored=int(right_censored)))
    for a,b in spans:
        if b > 120+days:
            continue
        by_actor = [j for j in journeys if a <= j["start"] <= b]
        total = Counter()
        for j in by_actor:
            total["ordinary_journeys"] += 1
            total["remote_journeys"] += j["remote"]
            total["overlapping_legs"] += j["overlapping_legs"]
            total["journeys_empty_days"] += j["days"]
            total["journeys_paid"] += j["paid"]
            total["journeys_waived"] += j["waived"]
            total["new_accept_episodes"] += j.get("new_jobs",0) > 0
            total["resumed_episodes"] += j.get("resumed_jobs",0) > 0
            total["new_accept_within_7"] += j.get("new_jobs",0) > 0 and j["accept_elapsed"] <= 7
            total["new_accept_within_30"] += j.get("new_jobs",0) > 0 and j["accept_elapsed"] <= 30
            total["matching_quoted_destination"] += j.get("matches_quoted_destination",0)
            total["accepted_at_intended_origin"] += j["outcome"] == "intended_origin"
            total["accepted_at_intermediate"] += j["outcome"] == "intermediate_work"
            total["accepted_at_another_origin"] += j["outcome"] == "another_origin"
            for kind in ("accept","delivery"):
                elapsed = j[kind+"_elapsed"]
                for h in (7,30):
                    total[kind+"_within_"+str(h)] += isinstance(elapsed,int) and elapsed <= h
                    after = j[kind+"_after_arrival"]
                    total[kind+"_within_"+str(h)+"_after_arrival"] += isinstance(after,int) and after <= h
            total["accept_right_censored"] += j["accept_right_censored"]
            total["delivery_right_censored"] += j["delivery_right_censored"]
        city_days = Counter()
        for n in fleet:
            keys = [(day,n) for day in range(a,b+1)]
            for k in keys:
                r = daily[k]
                if not flag(r,"enroute"):
                    city_days[n,r["city_id"]] += 1
            group = Counter()
            for k in keys:
                group.update(quote[k])
            def amount(kinds, field):
                return sum(group[k,field] for k in kinds)
            moves = ("empty","mixed")
            operating = ("npc_stay_service","npc_extra_service")
            row = dict(start=a,end=b,npc=n,departures=sum(flag(daily[k],"departed") for k in keys),
                delivered=sum(delivery[k] for k in keys),zero_days=sum(number(daily[k],"cash")<=1e-6 for k in keys),
                ending_cash=number(daily[keys[-1]],"cash"),reward=sum(rewards[k] for k in keys),
                travel_paid=amount(moves,"paid"),travel_waived=amount(moves,"waived"),
                stay_paid=amount(operating,"paid"),stay_quoted=amount(operating,"quoted_cost"),
                search_days=sum(k in search for k in keys))
            row["net_paid"] = row["reward"]-row["travel_paid"]-row["stay_paid"]
            row["net_full_quote"] = row["net_paid"]-row["travel_waived"]-(row["stay_quoted"]-row["stay_paid"])
            opening = run["opening"]["npcs"][n]["cash"] if a == 121 else number(daily[a-1,n],"cash")
            near(row["net_paid"],row["ending_cash"]-opening,(a,b,n,"cash period"))
            destination["npc_periods"].append(row)
            total["delivered_units"] += row["delivered"]
            total["end_logistics_cash"] += row["ending_cash"]
        destination["locations"].extend(dict(start=a,end=b,npc=n,city=c,stationary_days=count)
                                         for (n,c),count in sorted(city_days.items()))
        destination["periods"].append(dict(start=a,end=b,**total))
    if empty is None:
        return
    for length in (360,720,1440):
        if length > days:
            continue
        end = 120+length
        jobs = [r for (day,_),r in loaded.items() if day <= end]
        keys = [key for key in daily if key[0] <= end]
        known = [j for j in journeys if j["start"] <= end]
        slots = sum(int(r["capacity_used"]) for r in jobs)
        capacity = sum(int(r["npc_capacity"]) for r in jobs)
        cash = [number(daily[end,n],"cash") for n in fleet]
        destination["checkpoints"].append(dict(days=length,day=end,
            delivered=sum(delivery[k] for k in keys),
            last90=sum(delivery[k] for k in keys if k[0] > end-90),
            loaded_legs=len(jobs),empty_legs=sum(k[0]<=end for k in empty),
            low_load_legs=sum(int(r["capacity_used"])<=5 for r in jobs),
            loaded_fraction=slots/max(1,capacity),
            actual_reward=sum(rewards[k] for k in keys),logistics_cash=sum(cash),
            zero_npcs=sum(v<=1e-6 for v in cash),
            travel_paid=sum(quote[k][kind,"paid"] for k in keys for kind in ("mixed","empty")),
            travel_waived=sum(quote[k][kind,"waived"] for k in keys for kind in ("mixed","empty")),
            stay_paid=sum(quote[k][kind,"paid"] for k in keys for kind in ("npc_stay_service","npc_extra_service")),
            ordinary_episodes=len(known),remote_starts=sum(j["remote"] for j in known),
            overlapping_legs=sum(day<=end for j in known for day in j.get("overlap_days",[]))))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("input",type=Path)
    parser.add_argument("output",type=Path)
    parser.add_argument("--long",help="File label for the chosen 1,440-day continuation")
    args = parser.parse_args()
    out = args.output
    out.mkdir(parents=True,exist_ok=True)
    output = defaultdict(list)
    for r in csv_rows(OLD/"masters.csv"):
        assert sha256(Path(r["path"]).read_bytes()).hexdigest() == r["sha256"],r
    runs = {}
    for name,(trial,mode) in LABELS.items():
        run = load(args.input,name,360 if name.endswith("360") else 720)
        assert (run["trial"],run["carrier_search_mode"]) == (trial,mode)
        runs[name] = run
    for trial in ("B","S0"):
        plain = load(args.input,trial+"old",120)
        current = load(args.input,trial+"R0",120)
        compare(plain,current,True)
        assert current["rows"] == runs[trial+"R0long"]["rows"][:121]
        output["regression"].append(dict(name=trial+"_old_vs_R0",hashes=121,rng=current["rng"],equal=True))
    for mode in ("off","relay_v1"):
        a = load(args.input,"old-"+mode,120)
        b = load(args.input,"new-"+mode,120)
        compare(a,b,True)
        output["regression"].append(dict(name="old_vs_new_"+mode,hashes=121,rng=b["rng"],equal=True))
    reduced = load(args.input,"BR2reduced120",120)
    for level in ("full","off"):
        compare(reduced,load(args.input,"BR2"+level+"120",120),True)
        output["regression"].append(dict(name="BR2_reduced_vs_"+level,hashes=121,rng=reduced["rng"],equal=True))
    order_probe = args.input/"BR2IDs120.json"
    latest = load(args.input,"BR2IDs120",120) if order_probe.is_file() else reduced
    compare(reduced,latest,True)
    output["quote_order_sample"].extend(quoted_order_sample(latest))
    assert runs["BR2"]["rows"][:121] == reduced["rows"]
    assert runs["BR2"]["rows"][:361] == runs["BR2full360"]["rows"]
    prior = {r["run"]:r for r in csv_rows(OLD/"conditions.csv")}
    for trial in ("B","S0"):
        run = runs[trial+"R0long"]
        old = prior[trial+"720"]
        assert run["rows"][-1]["state"] == old["state"] and run["rows"][-1]["orders"] == old["orders"]
        assert run["rng"] == int(old["next_rng"])
    if args.long:
        long = load(args.input,args.long,1440)
        assert runs[args.long.removesuffix("long")]["rows"] == long["rows"][:721]
        runs[args.long] = long
    for name,run in runs.items():
        tick = perf_counter()
        raw = args.input/(name+".json")
        intermediate = args.input/("audit-"+name)
        intermediate.mkdir(exist_ok=True)
        aggregate(run,raw,intermediate,BASE,20)
        stats = audit_travel(run,intermediate)
        journey,empty,start,search,create,clear = trace_episodes(run)
        wait_days,intent_days = check_state(args.input,name,run,empty,start,search,create,clear)
        compact = defaultdict(list)
        periods(run,Path(run["trace"]),journey,search,compact,empty,start)
        for table, records in compact.items():
            output[table].extend(dict(run=name,**r) for r in records)
        for t in ("city_burden","npc","moves_margin","relay_wait_reasons","delivery_periods","npc_cost_periods","city_accounts","world_timeseries"):
            output[t].extend(dict(run=name,**r) for r in csv_rows(intermediate/(t+".csv")))
        audit = json.loads((intermediate/"audit.json").read_text())
        output["residuals"].append(dict(run=name,**{k:v for k,v in audit.items() if k in ("account_error","world_error","product_error","market_error","buffer_error","backlog_error")}))
        summary = Counter()
        for j in journey:
            summary[j["npc"],j["remote"],j["outcome"]] += 1
            if j["remote"]:
                output["remote_journeys"].append(dict(run=name,**{k:v for k,v in j.items() if k != "overlap_days"}))
        output["journey_outcomes"].extend(dict(run=name,npc=n,remote=r,outcome=o,episodes=count)
                                          for (n,r,o),count in sorted(summary.items()))
        counts = Counter()
        for r in rows(Path(run["trace"]),"carrier_search_blocks"):
            counts[r["npc"],r["stage"],r["blocked_city"],int(r["count"])] += 1
        output["blocks"].extend(dict(run=name,npc=n,stage=s,city=c,occupancy=o,count=count)
                                for (n,s,c,o),count in sorted(counts.items()))
        output["comparison"].append(dict(stats,run=name,trial=run["trial"],mode=run["carrier_search_mode"],
            days=run["days"],seed=run["seed"],wait_days=wait_days,intent_days=intent_days,
            ordinary_empty_episodes=len(journey),remote_starts=len(create)))
        load_line = raw.with_suffix(".log").read_text().splitlines()[-1]
        timings = dict(item.split("=") for item in load_line.split())
        output["conditions"].append(dict(run=name,base_sha=BASE,start=120,end=run["end_day"],trace=run["tracking"],
            hashes=len(run["rows"]),rng=run["rng"],last_state=run["rows"][-1]["state"],
            last_orders=run["rows"][-1]["orders"],**timings,step_seconds=run["step_usec"]/1e6,
            trace_bytes=sum(p.stat().st_size for p in Path(run["trace"]).iterdir()),
            checker_seconds=perf_counter()-tick))
    for table,values in sorted(output.items()):
        emit(out/(table+".csv"),values)


if __name__ == "__main__":
    main()
