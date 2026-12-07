"""Reconcile natural runs and aggregate observed turns separately from close-day quotes."""
import argparse
from collections import Counter, defaultdict
from hashlib import sha256
import json
from pathlib import Path
import re
from time import perf_counter

from gom_c01b3ar2_purchase_check import compare, read_run, rows
from gom_c02a_economy_diagnosis_check import aggregate, csv_rows, emit, number
from gom_c02b1_logistics_sensitivity_check import audit_travel
from gom_c02b2a_carrier_diagnosis_run import BASE

OLD = Path("others/tests/gom_c02b1_logistics_sensitivity")
DIAGNOSIS = Path("others/tests/gom_c02a_economy_diagnosis")
CARRIERS = ("NPC01", "NPC03", "NPC05", "NPC07", "NPC08", "NPC09")
PERIODS = ((121, 210), (391, 480), (661, 750), (751, 840), (1471, 1560))


def checked(path, days):
    run = read_run(path, days)
    assert run["rank_funds"] == 1000
    assert tuple(n for n, state in run["opening"]["npcs"].items() if state["role"] == "logistics") == CARRIERS
    assert all(state["cash"] == 200 for state in run["opening"]["npcs"].values())
    log = path.with_suffix(".log").read_text()
    assert log.startswith("Godot Engine v4.3.stable.official.77dcf97d8"), str(path)
    assert not re.search(r"SCRIPT ERROR|Assertion failed|Parse Error", log), str(path)
    known = ("ERROR: Resource file not found: res://ui/back/Worldmap.png",
             "ERROR: 1 resources still in use at exit")
    for line in log.splitlines():
        if line.startswith("ERROR:"):
            assert line.startswith(known), (str(path),line)
    return run


def compare_traces(first, second):
    a, b = Path(first["trace"]), Path(second["trace"])
    names = sorted(p.name for p in a.glob("*.csv"))
    assert names == sorted(p.name for p in b.glob("*.csv"))
    for name in names:
        assert sha256((a/name).read_bytes()).digest() == sha256((b/name).read_bytes()).digest(), name
    return len(names)


def flag(row, key):
    assert row[key] in ("true","false")
    return row[key] == "true"


def episodes(days):
    start = previous = city = None
    for day, location in days:
        if not location or previous is None or day != previous + 1 or location != city:
            if start is not None:
                yield start, previous, city, False
            start = day if location else None
        previous, city = day, location
    if start is not None:
        yield start, previous, city, True


def band(hops):
    return str(hops) if hops < 3 else "3+"


def classify_path(candidate, cash):
    plan = candidate["profile"]["best"]
    cost = plan["loaded_cost"] + candidate["empty_cost"]
    return dict(source=candidate["city"], destination=plan["dst"],
                days=candidate["days"], hops=candidate["hops"], cooldown=candidate["cooldown"],
                loaded_cost=plan["loaded_cost"], empty_cost=candidate["empty_cost"],
                goods_units=plan["units"], slots=plan["slots"], quoted_rewards=plan["rewards"],
                margin_before_stay=plan["rewards"]-cost,
                cash_covers_empty=int(cash+1e-6 >= candidate["empty_cost"]),
                cash_covers_empty_and_loaded=int(cash+1e-6 >= cost))


def report_run(name, run, input_dir, output):
    trace = Path(run["trace"])
    raw = input_dir/(name+".json.jsonl")
    observed = defaultdict(list)
    with raw.open() as handle:
        for line in handle:
            record = json.loads(line)
            observed[record["event"]].append(record)
    assert len(observed["close"]) == run["days"]
    assert len(observed["turn"]) == run["days"] * len(CARRIERS)
    turns = {(r["day"],r["npc"]["id"]):r for r in observed["turn"]}
    assert [r["npc"]["id"] for r in observed["turn"] if r["day"] == 121] == list(CARRIERS)
    for n,state in run["opening"]["npcs"].items():
        output["opening"].append(dict(run=name,npc=n,role=state["role"],city=state["city"],
            home=state["home_province"],cash=state["cash"],
            capacity=turns[121,n]["npc"]["cap"] if n in CARRIERS else "",
            province_lock=turns[121,n]["npc"]["lock"] if n in CARRIERS else ""))
    closes = {(r["day"],a["id"]):a for r in observed["close"] for a in r["actors"]}
    assert len(turns) == len(closes) == run["days"] * len(CARRIERS)
    assert all(a["cap"] == 30 and not a["lock"] for a in closes.values())
    daily = {(int(r["day"]),r["npc_id"]):r for r in rows(trace,"npc_daily") if r["npc_id"] in CARRIERS}
    assert daily.keys() == closes.keys()
    for key, a in closes.items():
        assert a["city"] == daily[key]["city_id"] and a["enroute"] == flag(daily[key],"enroute")
        assert abs(a["cash"] - number(daily[key],"cash")) < 1e-6
    delivered = Counter()
    for row in rows(trace,"mixed_jobs"):
        if row["phase"] == "delivered":
            delivered[int(row["day"]),row["npc"]] += int(row["qty"])
    waived = Counter()
    for row in rows(trace,"finance_npc_recirculation_daily"):
        if row["kind"] != "npc_stay_service":
            waived[int(row["day"]),row["npc_id"]] += number(row,"waived")
    exact = {(r["day"],r["npc"]):r["profile"] for r in observed["direct"]}
    search = {(r["day"],r["npc"]):r for r in observed["search"]}
    recoveries = Counter()
    relay_events = Counter()
    for row in rows(trace,"relay_recovery"):
        day = int(row["day"])
        if row["event"] == "depart":
            recoveries[day,row["npc"]] += 1
        relay_events[day,row["event"],row["detail"]] += 1
    for row in rows(trace,"relay_custody"):
        relay_events[int(row["day"]),"custody",row["phase"]] += 1
    for row in rows(trace,"mixed_movements"):
        if row["phase"].endswith("failed"):
            relay_events[int(row["day"]),"movement",row["phase"]] += 1
    accepted_ids = {(int(r["day"]),r["npc"],int(r["job_id"])) for r in rows(trace,"mixed_jobs")
                    if r["phase"]=="accepted"}
    coverage = {(r["day"],r["npc"]):r for r in observed["coverage"]}
    for n in CARRIERS:
        keys = [(d,n) for d in range(121,run["end_day"]+1)]
        assert turns[keys[0]]["npc"]["city"] == run["opening"]["npcs"][n]["city"]
        for kind in ("stationary_city", "no_departure", "no_delivery"):
            states = []
            for key in keys:
                a, r = closes[key], daily[key]
                value = a["city"] if not a["enroute"] else ""
                if kind == "no_departure":
                    value = "any" if not flag(r,"departed") else ""
                elif kind == "no_delivery":
                    value = "any" if not delivered[key] else ""
                states.append((key[0],value))
            for start, end, city, censored in episodes(states):
                if end-start+1 >= 7:
                    output["episodes"].append(dict(run=name,npc=n,kind=kind,city=city,start=start,end=end,
                                                    days=end-start+1,right_censored=int(censored)))
    window = [(a,b) for a,b in PERIODS if b <= run["end_day"]]
    for start, end in window:
        period = [(d,n) for d in range(start,end+1) for n in CARRIERS]
        locations, eligible, flags, primary = (Counter() for _ in range(4))
        geography = defaultdict(Counter)
        by_npc_coverage = defaultdict(Counter)
        for n in CARRIERS:
            keys = [key for key in period if key[1] == n]
            output["npc_periods"].append(dict(run=name,start=start,end=end,npc=n,
                departures=sum(flag(daily[key],"departed") for key in keys),
                arrivals=sum(flag(daily[key],"arrived") for key in keys),
                empty_departures=sum(daily[key]["depart_kind"]=="empty" for key in keys),
                recovery_departures=sum(recoveries[key] for key in keys),
                delivered_units=sum(delivered[key] for key in keys),
                stationary_days=sum(not closes[key]["enroute"] for key in keys),
                zero_cash_days=sum(closes[key]["cash"] <= 1e-6 for key in keys),
                end_cash=closes[keys[-1]]["cash"],travel_waived=sum(waived[key] for key in keys)))
        for key in period:
            t, a, r = turns[key], closes[key], daily[key]
            if not a["enroute"]:
                locations[a["city"],key[1]] += 1
            if a["enroute"] and a["arrival"] <= key[0] and not flag(r,"departed"):
                primary["arrival_pending"] += 1
            elif flag(r,"departed"):
                primary["departed"] += 1
            elif a["enroute"]:
                primary["in_transit"] += 1
            elif t["arrived"] and not t["redepart"]:
                primary["arrival_cooldown"] += 1
            elif any(a["cargo"].values()) or a["kind"] or t["assigned"]:
                primary["cargo_or_job_or_assignment"] += 1
            else:
                primary["stationary_no_departure_unresolved"] += 1
                eligible[a["city"],key[1]] += 1
            if t["local"]:
                flags["co_located_at_turn"] += 1
            if t["arriving"]:
                flags["incoming_to_same_city_at_turn"] += 1
            if key in search:
                flags["actual_empty_search_sample"] += 1
                if search[key]["blocked"]:
                    flags["occupied_blocks_feasible_origin_at_search"] += 1
                if not search[key]["plan"]:
                    flags["actual_empty_search_no_selection"] += 1
            if key not in coverage or flag(r,"departed"):
                continue
            c = coverage[key]
            if c["assigned"] or t["assigned"] or (t["arrived"] and not t["redepart"]):
                continue
            buckets = defaultdict(list)
            by_city = c["candidates"]
            for candidate in by_city:
                for reason, count in candidate["profile"]["counts"].items():
                    flags[f"close_origin_{band(candidate['hops'])}_{reason}_lanes"] += count
                if candidate["profile"]["best"]:
                    buckets[band(candidate["hops"])].append(candidate)
            for candidate in by_city:
                location = geography[candidate["city"]]
                location["origin_quotes"] += 1
                location["feasible_origin_quotes"] += int(bool(candidate["profile"]["best"]))
                location["funds_only_lanes"] += candidate["profile"]["counts"]["funds_only"]
                if candidate["hops"] <= 1:
                    location["local_or_adjacent_quoter_person_days"] += 1
            funds = any(x["profile"]["counts"]["funds_only"] for x in by_city)
            near_funds = any(x["hops"] <= 1 and x["profile"]["counts"]["funds_only"] for x in by_city)
            classification = ("local" if buckets["0"] else "adjacent" if buckets["1"]
                              else "remote_only" if buckets["2"] or buckets["3+"] else "no_feasible_origin")
            flags["close_samples_eligible_no_departure"] += 1
            flags["close_samples_"+classification] += 1
            flags["close_samples_has_funds_only"] += int(funds)
            summary = by_npc_coverage[key[1],c["city"]]
            summary["samples"] += 1
            summary[classification] += 1
            summary["near_funds"] += int(near_funds)
            summary["any_funds"] += int(funds)
            observed_direct = exact.get(key)
            if observed_direct is not None:
                summary["exact_direct_checked"] += 1
                summary["exact_direct_nonempty"] += int(bool(observed_direct["best"]))
            summary["actual_empty_search"] += int(key in search)
            summary["occupied_with_opportunity"] += int(bool(search.get(key,{}).get("blocked")))
            for distance, candidates in buckets.items():
                if not candidates:
                    continue
                first = min(candidates,key=lambda item:(item["days"]+item["cooldown"],item["hops"],item["city"]))
                best = max(candidates,key=lambda item:item["profile"]["best"]["score"])
                flags["close_sample_has_"+distance] += 1
                for selection, result in (("fastest",first),("best_score",best)):
                    output["distances"].append(dict(run=name,start=start,end=end,day=key[0],npc=key[1],
                        city=c["city"],distance=distance,selection=selection,feasible_origins=len(candidates),
                        cash=c["cash"],**classify_path(result,c["cash"])))
        output["locations"].extend(dict(run=name,start=start,end=end,city=city,npc=n,stationary_person_days=count,
            eligible_no_departure_person_days=eligible[city,n]) for (city,n),count in sorted(locations.items()))
        output["reasons"].extend(dict(run=name,start=start,end=end,basis=basis,reason=reason,count=count)
            for basis,counts in (("all_person_days",primary),("nonexclusive_observation",flags))
            for reason,count in sorted(counts.items()))
        output["coverage"].extend(dict(run=name,start=start,end=end,npc=n,city=city,**v)
            for (n,city),v in sorted(by_npc_coverage.items()))
        output["geography"].extend(dict(run=name,start=start,end=end,origin=city,**v)
            for city,v in sorted(geography.items()))
        by_stage = Counter()
        for (day,stage,reason),count in relay_events.items():
            if start <= day <= end:
                by_stage[stage,reason] += count
        output["relay_activity"].extend(dict(run=name,start=start,end=end,stage=stage,detail=reason,events=count)
            for (stage,reason),count in sorted(by_stage.items()))
        output["periods"].append(dict(run=name,start=start,end=end,delivered_units=sum(delivered[k] for k in period),
            departures=sum(flag(daily[k],"departed") for k in period),
            travel_waived=sum(waived[k] for k in period)))
    for r in observed["competition"]:
        day = r["day"]
        for job in r["movement"]["jobs"]:
            assert (day,r["npc"],job["job_id"]) in accepted_ids
        before = r["before"]
        for later in r["later"]:
            after = later["after"]
            later_key = (day,later["npc"])
            at_turn = exact.get(later_key,{}).get("best",{})
            output["competition"].append(dict(run=name,day=day,city=r["city"],first=r["npc"],later=later["npc"],
                before_destination=before["dst"],before_units=before["units"],before_score=before["score"],
                after_destination=after.get("dst",""),after_units=after.get("units",0),
                after_score=after.get("score",0),later_direct_observed=int(later_key in exact),
                later_direct_units=at_turn.get("units",0),later_departed=daily[later_key]["departed"],
                job_ids=" ".join(str(j["job_id"]) for j in r["movement"]["jobs"]),
                order_ids=" ".join(str(j["origin_order_id"]) for j in before["jobs"])))
    for r in observed["search"]:
        for city, plan in r["blocked"].items():
            output["occupied"].append(dict(run=name,day=r["day"],npc=r["npc"],city=r["city"],
                blocked_origin=city,destination=plan["dst"],units=plan["units"],score=plan["score"],
                empty_destination_carriers=" ".join(n for n,dst in turns[r["day"],r["npc"]]["occupied"] if dst == city),
                chosen_origin=r["plan"].get("destination_city","")))
    return dict(observation_bytes=raw.stat().st_size, exact_direct_samples=len(exact),
                exact_direct_valid_plans=sum(bool(x["best"]) for x in exact.values()),
                coverage_samples=len(coverage),turn_samples=len(turns))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    output = defaultdict(list)
    for master in csv_rows(DIAGNOSIS/"masters_sha256.csv"):
        assert sha256(Path(master["path"]).read_bytes()).hexdigest() == master["sha256"], master
        output["masters"].append(master)
    old = {r["run"]:r for r in csv_rows(OLD/"conditions.csv")}
    old_base = {r["run"]:r for r in csv_rows(DIAGNOSIS/"conditions.csv")}
    lengths = {"S0720":720,"B720":720,"B1440":1440}
    runs = {name:checked(args.input/(name+".json"),days) for name,days in lengths.items()}
    prior = {"S0720":old_base["mid"],"B720":old["B720"],"B1440":old["B1440"]}
    for trial in ("S0","B"):
        first = checked(args.input/(trial+"plain120.json"),120)
        second = checked(args.input/(trial+"on120.json"),120)
        compare(first,second,True)
        short_csv = 0
        if trial == "B":
            traced = checked(args.input/"Bplaintrace120.json",120)
            compare(traced,second,True)
            short_csv = compare_traces(traced,second)
        assert runs[trial+"720"]["rows"][:121] == second["rows"]
        output["regression"].append(dict(trial=trial,hashes=121,next_rng=first["rng"],trace_csv_equal=short_csv,
                                          state_orders_rng="equal"))
    assert runs["B720"]["rows"] == runs["B1440"]["rows"][:721]
    for name,run in runs.items():
        started = perf_counter()
        prev = prior[name]
        assert run["rows"][-1]["state"] == (prev.get("state_hash") or prev["final_state"])
        assert run["rows"][-1]["orders"] == (prev.get("orders_hash") or prev["final_orders"])
        assert run["rng"] == int(prev["next_rng"])
        intermediate = args.input/("audit-"+name)
        intermediate.mkdir(exist_ok=True)
        aggregate(run,args.input/(name+".json"),intermediate,BASE)
        audit_travel(run,intermediate)
        for table in ("moves_margin","city_burden","npc_travel","relay_wait_reasons","delivery_periods"):
            output[table].extend(dict(run=name,**r) for r in csv_rows(intermediate/(table+".csv")))
        audit = json.loads((intermediate/"audit.json").read_text())
        output["residuals"].append(dict(run=name,**{k:v for k,v in audit.items() if "error" in k and not isinstance(v,(dict,list))}))
        stats = report_run(name,run,args.input,output)
        baseline_total = next(r for r in csv_rows(OLD/"comparison.csv") if r["run"] == name)
        near_total = sum(number(r,"qty") for r in csv_rows(intermediate/"delivery_periods.csv") if r["bucket"] == "90")
        assert near_total == number(baseline_total,"delivered_qty")
        assert next(r["delivered_units"] for r in output["periods"] if r["run"] == name and r["end"] == run["end_day"]) == number(baseline_total,"last90_qty")
        log = (args.input/(name+".log")).read_text().splitlines()[-1]
        load = dict(field.split("=") for field in log.split())
        output["conditions"].append(dict(run=name,sha=BASE,seed=run["seed"],start=run["start_day"],end=run["end_day"],
            days=run["days"],trace=run["tracking"],hashes=len(run["rows"]),next_rng=run["rng"],
            state=run["rows"][-1]["state"],orders=run["rows"][-1]["orders"],**stats,**load,
            step_seconds=run["step_usec"]/1e6,checker_seconds=perf_counter()-started,
            trace_bytes=sum(p.stat().st_size for p in Path(run["trace"]).iterdir() if p.is_file())))
    prior_comparison = list(csv_rows(OLD/"comparison.csv"))
    for r in prior_comparison:
        if r["run"] in ("S0720","B720","D720","S01440","B1440"):
            keys = ("run","source","days","delivered_qty","last90_qty","loaded_moves","empty_moves",
                    "recovery_moves","load_rate","reward_paid","travel_waived","zero_ending","last_cash_logistics")
            output["prior_comparison"].append({k:r[k] for k in keys})
    for label in ("S0on120","Bon120","Bplaintrace120"):
        path = args.input/(label+".log")
        elapsed = dict(item.split("=") for item in path.read_text().splitlines()[-1].split())
        output["short_load"].append(dict(run=label,**elapsed))
    for table, records in sorted(output.items()):
        emit(args.output/(table+".csv"),records)


if __name__ == "__main__":
    main()
