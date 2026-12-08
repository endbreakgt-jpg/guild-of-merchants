"""Read-only projections of selected land records."""
import json


def named_funds(funds):
    return dict(
        private={key.split("/")[1]: value for key, value in funds.items() if key.startswith("city_private/")},
        public={key.split("/")[1]: value for key, value in funds.items() if key.endswith("/funds")},
        treasury={key.split("/")[1]: value for key, value in funds.items() if key.endswith("/treasury")},
        player=funds.get("player/YOU/"),
    )


def prices(row, formation, base, line, phase):
    evidence = dict(base=base)
    if formation:
        evidence.update(formation)
        evidence.update(pricing_qty=formation["qty"], phase="after_core_commit", line=line)
        opening = formation["opening_mid"]
        evidence["move_pct"] = 100 * (formation["mid"] - opening) / opening if opening else None
    elif row:
        evidence.update(phase=phase, line=line)
    if row:
        evidence.update({key: row[key] for key in ("mid", "bid", "ask", "target") if key in row})
        evidence["ratio"] = row["mid"] / base if base else None
    return evidence


def actor_day(db, meta, day, flags):
    rows = db.execute("SELECT kind,body FROM land_entity WHERE day=? AND kind IN ('actor','profit_actor') ORDER BY id,kind", (day,))
    actor = {}
    coverage = None
    for kind, body in rows:
        row = json.loads(body)
        if kind == "actor":
            coverage = "all"
            actor[row["id"]] = row
        elif row["id"] not in actor:
            coverage = coverage or "profit_only"
            actor[row["id"]] = dict(row, role="profit")
    edges = {(src, dst): route["route_id"] for route in meta["routes"]
             for src, dst in ((route["from"], route["to"]), (route["to"], route["from"]))}
    for row in actor.values():
        movement = row.get("carrier_job") or {}
        start = movement.get("departure_day", row.get("departure_day"))
        finish = row.get("arrival_day")
        src, dst = row["city"], row.get("dest")
        route = edges.get((src, dst))
        used = sum(meta["products"][p]["size"] * q for p, q in row["cargo"].items()) if "cargo" in row else None
        leg = None
        if row["enroute"] and route and type(start) is int and type(finish) is int and start <= day < finish:
            if movement.get("source_city", src) == src and movement.get("destination_city", dst) == dst:
                leg = dict(src=src, dst=dst, departure=start, arrival=finish, route=route,
                           movement=movement.get("movement_id") or f"{row['id']}@{start}",
                           progress=(day - start) / (finish - start))
        state = "travel" if row["enroute"] else "waiting" if row["id"] in flags.get("waits", {}) else "stationary"
        yield dict(row, leg=leg, used=used, state=state, coverage=coverage)
