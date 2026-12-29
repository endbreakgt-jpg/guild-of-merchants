"""Compare exactly one selection and aligned run periods."""
import json
import math

from contract import require

COUNT_KEYS = ("buy_pairs", "job_depart", "job_deliver", "capacity_days", "empty_legs", "paid_G", "profit_depart", "profit_sale")


def compatibility(a, b):
    blocks = []
    for field in ("source_kind", "units", "fingerprint", "master_sources", "routes", "ports", "warehouses"):
        if a.get(field) is None or a.get(field) != b.get(field):
            blocks.append(field)
    for key in ("image_sha256", "positions", "waypoints", "script_sha256", "scene_sha256"):
        if a["map"].get(key) is None or a["map"].get(key) != b["map"].get(key):
            blocks.append("map." + key)
    if a.get("geography_sha256") and b.get("geography_sha256") and a["geography_sha256"] != b["geography_sha256"]:
        blocks.append("geography_sha256")
    differences = {}
    settings_a, settings_b = a["settings"] or {}, b["settings"] or {}
    for key in sorted(settings_a.keys() | settings_b.keys()):
        if settings_a.get(key) != settings_b.get(key):
            differences[key] = [settings_a.get(key), settings_b.get(key)]
    for field in ("start", "end", "kind", "seed", "price_fingerprint", "complete", "starting_total_G"):
        if a.get(field) != b.get(field):
            differences[field] = [a.get(field), b.get(field)]
    return blocks, differences


def comparison_metrics(db, meta, day, group, tier):
    start = meta["start"]
    if day > meta["end"]:
        return None
    weekday = db.execute("SELECT funds FROM days WHERE day=?", (day,)).fetchone()
    markets = db.execute("SELECT count(*) FROM market WHERE day=?", (day,)).fetchone()[0]
    stats = dict(total_G=math.fsum(json.loads(weekday[0]).values()), markets=markets or None)
    tally = {key: 0 for key in COUNT_KEYS}
    eligible = True
    desired, unmet, group_days = 0.0, 0.0, 0
    for (body,) in db.execute("SELECT body FROM land_day WHERE day>? AND day<=? ORDER BY day", (start, day)):
        values = json.loads(body)
        counts = values.get("counts", values.get("derived_counts", {}))
        if not all(key in counts for key in COUNT_KEYS):
            eligible = False
        for key in COUNT_KEYS:
            tally[key] += counts.get(key, 0)
        group_item = values.get("group", {}).get(group + ":" + tier)
        if group_item:
            desired += group_item["desired"]
            unmet += group_item["unmet"]
            group_days += 1
    if meta["availability"]["city_detail"] and day > start:
        for (body,) in db.execute("SELECT body FROM city_day WHERE day>? AND day<=? ORDER BY day", (start, day)):
            doc = json.loads(body)
            for key, row in doc["classes"].items():
                if key.split(":", 1)[1] == f"{group}:{tier}":
                    desired += row[1]
                    unmet += row[5]
        group_days = day - start
    stats.update(group_rate=(desired - unmet) / desired if desired and group_days == day - start else None)
    stats.update({k: v if eligible and day > start else None for k, v in tally.items()})
    return stats


def compare(db_a, db_b, a, b, *, elapsed, group, tier):
    require(group in a["groups"] and group in b["groups"] and tier in ("low", "mid", "high"), "比較対象の生活群/階層が不正")
    blocks, conditions = compatibility(a, b)
    left_day, right_day = a["start"] + elapsed, b["start"] + elapsed
    details = dict(compatible=not blocks, blocked_by=blocks, differences=conditions,
                   left_day=left_day, right_day=right_day, in_range=left_day <= a["end"] and right_day <= b["end"])
    if blocks or not details["in_range"]:
        return details
    left, right = comparison_metrics(db_a, a, left_day, group, tier), comparison_metrics(db_b, b, right_day, group, tier)
    details.update(left=left, right=right, delta={k: right[k] - value if value is not None and right[k] is not None else None
                                               for k, value in left.items()})
    return details


def core_counts(row):
    """Derive the comparison counters from committed detailed records."""
    counts = dict.fromkeys(COUNT_KEYS, 0)
    counts["buy_pairs"] = sum(item.get("buy_qty", item["buy_floor"]) > 0
                              for city in row["forecast"].values() for item in city.values())
    for event in row["events"]:
        kind = event["type"]
        if kind in ("profit_depart", "profit_sale"):
            counts[kind] += 1
        if kind not in ("carrier_depart", "carrier_arrive"):
            continue
        movement = event["movement"]
        jobs = movement.get("jobs", [movement] if movement["movement_kind"] == "commission" else [])
        if kind == "carrier_depart":
            counts["job_depart"] += sum(not job.get("relayed", False) for job in jobs)
            counts["capacity_days"] += sum(job["capacity_used"] * movement["days"] for job in jobs)
            counts["empty_legs"] += movement["movement_kind"] == "empty"
            if "recirculation_travel" in movement:
                counts["paid_G"] += movement["recirculation_travel"]["paid"]
        elif movement.get("hub") != movement["destination_city"]:
            counts["job_deliver"] += len(jobs)
    return counts
