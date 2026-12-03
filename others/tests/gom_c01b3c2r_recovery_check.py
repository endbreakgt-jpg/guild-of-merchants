"""Independent custody, accounts, recovery assignments and wait distribution."""
import argparse
from collections import Counter
from math import ceil
from pathlib import Path
import json
from statistics import mean, median

from gom_c01b3c2_relay_check import audit
from gom_c01b3ar2_purchase_check import compare, read_run, rows


def distribution(values):
    values = sorted(values)
    if not values:
        return {"count": 0}
    return {
        "count": len(values), "mean": mean(values), "median": median(values),
        "p90": values[ceil(len(values) * 0.9) - 1], "max": values[-1],
        **{f"at_least_{days}": sum(value >= days for value in values) for days in (7, 14, 30)},
    }


def recovery_audit(run):
    trace = Path(run["trace"])
    meta = json.loads((trace / "session.txt").read_text())
    result = audit(run, Path("data"))
    manifests = {}
    arrivals = {}
    pickups = {}
    completed = set()
    for row in rows(trace, "relay_custody"):
        jid, phase = row["job"], row["phase"]
        day = int(row["day"])
        if phase == "reserve":
            manifests[jid] = row
        if phase == "unload":
            arrivals[jid] = day
        if phase == "pickup":
            pickups[jid] = day
        if phase == "deliver":
            completed.add(jid)

    end = run["end_day"]
    delivered_waits = [pickups[jid] - arrivals[jid] for jid in completed]
    uncollected_ages = [end - day for jid, day in arrivals.items() if jid not in pickups]
    running_waits = [day - arrivals[jid] for jid, day in pickups.items() if jid not in completed]
    result["delivered_wait"] = distribution(delivered_waits)
    result["stored_right_censored"] = distribution(uncollected_ages)
    result["collected_in_transit_wait"] = distribution(running_waits)
    result["uncollected_not_unloaded"] = len(manifests.keys() - arrivals.keys())
    result["destination_markets"] = len({manifests[j]["destination"] for j in completed})
    result["destination_city_products"] = len({(manifests[j]["destination"], manifests[j]["pid"]) for j in completed})

    if meta.get("relay_mode") != "relay_v2":
        return result

    reasons = Counter()
    latest_wait = {}
    for row in rows(trace, "relay_wait"):
        day, jid, reason = int(row["day"]), row["job"], row["reason"]
        if reason in ("picked_up", "unload_pending"):
            continue
        assert arrivals[jid] <= day < pickups.get(jid, end + 1)
        assert int(row["waiting_days"]) == day - arrivals[jid]
        previous = latest_wait.get(jid)
        expected = 1
        if previous:
            assert previous[0] < day
            if previous[:2] == (day - 1, reason):
                expected += previous[2]
        assert int(row["consecutive_days"]) == expected
        latest_wait[jid] = (day, reason, expected)
        reasons[reason] += 1
    assert sum(reasons.values()) == sum(pickups.get(jid, end + 1) - day for jid, day in arrivals.items())
    result["stored_job_days_by_reason"] = reasons

    physical_moves = {(r["day"], r["npc_id"], r["city_id"]) for r in rows(trace, "finance_npc_recirculation_daily")
                      if r["kind"] == "empty"}
    owners = {}
    active = {}
    events = Counter()
    for row in rows(trace, "relay_recovery"):
        jid, npc, event = row["job"], row["npc"], row["event"]
        assert jid in arrivals and manifests[jid]["first_carrier"] != npc
        if event == "assign":
            assert npc not in owners and jid not in active
            owners[npc] = jid
            active[jid] = npc
        elif event == "release":
            assert active.pop(jid) == npc and owners.pop(npc) == jid
        elif event in ("depart", "arrive"):
            assert active[jid] == npc
            if event == "depart":
                assert (row["day"], npc, row["detail"]) in physical_moves
        else:
            assert event == "attempt_failed"
        events[event, row["detail"] if event in ("release", "attempt_failed") else "all"] += 1
    assert not active.keys() & pickups.keys()
    result["recovery_events"] = {f"{event}:{detail}": count for (event, detail), count in events.items()}
    result["allocated_at_end"] = len(active)

    estimates = {}
    for row in rows(trace, "relay_quote_accepted"):
        jid = row["job"]
        assert jid not in estimates and jid in manifests
        arrival, wait = int(row["eta"]), int(row["wait"])
        assert 0 <= wait <= 7 and arrival >= wait
        estimates[jid] = wait
    assert estimates.keys() == manifests.keys()
    errors = [pickups[jid] - arrivals[jid] - estimates[jid] for jid in pickups]
    result["estimated_wait"] = distribution(estimates.values())
    result["estimate_error_collected"] = {
        "count": len(errors), "mean": mean(errors) if errors else None,
        "p90": sorted(errors)[ceil(len(errors)*0.9)-1] if errors else None,
        "max": max(errors, default=None),
    }
    return result


def main():
    p = argparse.ArgumentParser()
    p.add_argument("days", type=int)
    p.add_argument("run", type=Path)
    p.add_argument("--seed", type=int, default=40401)
    p.add_argument("--equal", type=Path)
    p.add_argument("--audit", type=Path)
    args = p.parse_args()
    run = read_run(args.run, args.days, args.seed)
    if args.equal:
        compare(run,read_run(args.equal,args.days,args.seed),True)
    if args.audit:
        args.audit.write_text(json.dumps(recovery_audit(run),indent=2,default=str) + "\n")
    print("OK")


if __name__ == "__main__":
    main()
