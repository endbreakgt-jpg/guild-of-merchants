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


def venue_rows(db, day, kind, city, product):
    return [json.loads(row[0]) for row in db.execute(
        "SELECT body FROM land_entity WHERE day=? AND kind=? AND city=? AND product=? ORDER BY id",
        (day, kind, city, product))]


def panel(db, day, city, product, flags):
    record = db.execute("SELECT body FROM land_forecast WHERE day=? AND city=? AND product=?",
                        (day, city, product)).fetchone()
    layer = {}
    for c, body in db.execute("SELECT city,body FROM land_forecast WHERE day=? AND product=?", (day, product)):
        item = json.loads(body)
        layer[c] = dict(buy=item.get("buy_qty", item.get("buy_floor")), sell=item.get("sell_floor"))
    for (body,) in db.execute("SELECT body FROM land_entity WHERE day=? AND kind='arrivals' AND product=?", (day, product)):
        arrival = json.loads(body)
        entry = layer.setdefault(arrival["dst"], {})
        key = arrival["kind"]
        entry[key] = entry.get(key, 0) + arrival["qty"]
    for entry in layer.values():
        if "rejects" in flags:
            for key in ("confirmed", "provisional"):
                entry.setdefault(key, 0)
    return dict(forecast=json.loads(record[0]) if record else None, layer=layer,
                orders=venue_rows(db, day, "order", city, product),
                storage=venue_rows(db, day, "storage", city, product),
                arrivals=venue_rows(db, day, "arrivals", city, product),
                arrivals_before=venue_rows(db, day, "arrivals_before", city, product),
                metrics=flags.get("counts"), world_group=flags.get("group"), rejects=flags.get("rejects"),
                waits=flags.get("waits"), search=flags.get("search"),
                funds_before=flags.get("funds_before_land"),
                routes=route_totals(db, day, day), route_observed="funds_before_land" in flags)


def route_totals(db, start, end, route=None):
    """Attribute completed departure records to their actual directional leg."""
    result = {}
    for _, raw in db.execute("""SELECT day,body FROM land_event WHERE day BETWEEN ? AND ?
                                AND type IN ('carrier_depart','profit_depart') ORDER BY day,sequence""", (start, end)):
        item = json.loads(raw)
        origin = item.get("movement", {})
        if item["type"] == "carrier_depart":
            src, dst = origin["source_city"], origin["destination_city"]
            capacity = origin.get("capacity_used", 0 if origin["movement_kind"] == "empty" else None)
            days = origin["days"]
            paid = origin.get("recirculation_travel", {}).get("paid")
            empty = origin["movement_kind"] == "empty"
            scope = "logistics"
        else:
            src, dst = item["src"], item["dst"]
            # Profit departure has qty but no recorded capacity or actual paid amount in this event.
            capacity, paid = None, None
            days = item["arrival_day"] - item["departure_day"]
            empty = False
            scope = "profit"
        if route and (src, dst) != route:
            continue
        entry = result.setdefault((src, dst, scope), dict(src=src, dst=dst, scope=scope, departures=0,
                                  cap=0, capacity_days=0, empty=0, paid_G=0, cap_records=0, paid_records=0))
        entry["departures"] += 1
        entry["empty"] += empty
        if capacity is not None:
            entry["cap"] += capacity
            entry["capacity_days"] += capacity * days
            entry["cap_records"] += 1
        if paid is not None:
            entry["paid_G"] += paid
            entry["paid_records"] += 1
    for entry in result.values():
        if entry["cap_records"] == 0:
            entry.update(cap=None, capacity_days=None)
        if entry["paid_records"] == 0:
            entry["paid_G"] = None
    return sorted(result.values(), key=lambda r: (r["src"], r["dst"], r["scope"]))


def event_page(db, day, last, kind, ident, cursor):
    """Page by source key; the filters are named IDs, never WHERE fragments."""
    columns = "e.day,e.phase,e.sequence,e.body,d.line"
    sql = f"SELECT {columns} FROM land_event e JOIN days d USING(day)"
    params = [day, last, cursor[0], cursor[0], cursor[1]]
    condition = "e.day BETWEEN ? AND ? AND (e.day > ? OR (e.day = ? AND e.sequence > ?))"
    if kind:
        sql += " JOIN land_event_ref r ON (e.day,e.phase,e.sequence)=(r.day,r.phase,r.sequence)"
        condition += " AND r.kind=? AND r.id=?"
        params += [kind, ident]
    results = [dict(json.loads(row["body"]), line=row["line"]) for row in db.execute(
        sql + " WHERE " + condition + " ORDER BY e.day,e.sequence LIMIT 51", params)]
    tail = results[49] if len(results) == 51 else None
    return dict(rows=results[:50], more=f"{tail['day']}:{tail['sequence']}" if tail else None)


def settlement_page(db, day, city, subject=None):
    """Filter by recorded account references. Association through a city is contextual."""
    matches = []
    for row in db.execute("""SELECT e.body,d.line FROM land_event e JOIN days d USING(day)
                             WHERE e.day=? AND e.type='settlement' ORDER BY e.sequence""", (day,)):
        item = json.loads(row["body"])
        for debit, credit, amount, reason in item["legs"]:
            accounts = (debit, credit)
            direct = bool(subject and any(a[0] == "escrow" and a[1] == subject for a in accounts))
            if direct or any(a[1] == city for a in accounts):
                matches.append(dict(sequence=item["sequence"], line=row["line"], debit=debit, credit=credit,
                                    amount=amount, reason=reason, relationship="id" if direct else "city"))
    return matches
