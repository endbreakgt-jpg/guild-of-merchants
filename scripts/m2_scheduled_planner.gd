extends RefCounted

# M2-2: Pure timetable, sea freight fee, and FIFO stowage planner (RefCounted).
# Holds NO mutable state, NO copies of items, and NO wallet copies.
# The ledger (scripts/m2_owned_freight.gd) re-verifies every plan before commit.

const PORT_A := "RE0003"
const PORT_B := "RE0017"
const SCHEDULE_PERIOD := 10
const SAIL_DAYS := 4
const HANDLE_DAYS := 1
const DEFAULT_CAPACITY := 60
const RATE_PER_SIZE_DAY := 0.02
const MAX_DAY := 10000000
const MAX_LOAD := 1000000000
const EPS := 1e-7


static func _ok(data: Dictionary = {}) -> Dictionary:
    var out := data.duplicate(true)
    out["ok"] = true
    return out


static func _err(reason: String, detail: String = "") -> Dictionary:
    return {"ok": false, "reason": reason, "detail": detail}


static func _is_strict_int(v: Variant) -> bool:
    return typeof(v) == TYPE_INT


static func _is_nonempty_str(v: Variant) -> bool:
    if typeof(v) != TYPE_STRING:
        return false
    return not String(v).strip_edges().is_empty()


static func _is_finite_num(v: Variant) -> bool:
    var t := typeof(v)
    if t != TYPE_INT and t != TYPE_FLOAT:
        return false
    return is_finite(float(v))


static func make_sail_key(from_port: String, to_port: String, depart_day: int) -> String:
    return "%s->%s@%d" % [from_port, to_port, depart_day]


static func calc_sea_fee(load_units: int, sail_days: int = SAIL_DAYS, rate: float = RATE_PER_SIZE_DAY) -> float:
    if load_units < 0 or load_units > MAX_LOAD or sail_days <= 0 or not is_finite(rate) or rate < 0.0:
        return NAN
    var val := float(load_units) * float(sail_days) * rate
    if not is_finite(val):
        return NAN
    return val


static func validate_sea_config(raw_sea: Variant, loc_set: Dictionary, routes: Dictionary, init_day: int) -> Dictionary:
    if typeof(raw_sea) != TYPE_DICTIONARY:
        return _err("invalid_sea_config_type")
    var sc: Dictionary = raw_sea
    if not sc.has("first_day") or not _is_strict_int(sc["first_day"]):
        return _err("invalid_sea_first_day")
    var first_day: int = int(sc["first_day"])
    if first_day < 0 or first_day > MAX_DAY:
        return _err("invalid_sea_first_day_range")
    if init_day > first_day:
        return _err("sea_init_day_after_first_day")

    var port_a := PORT_A
    if sc.has("port_a"):
        if not _is_nonempty_str(sc["port_a"]):
            return _err("invalid_sea_port_a")
        port_a = String(sc["port_a"])
    var port_b := PORT_B
    if sc.has("port_b"):
        if not _is_nonempty_str(sc["port_b"]):
            return _err("invalid_sea_port_b")
        port_b = String(sc["port_b"])
    if port_a != PORT_A or port_b != PORT_B:
        return _err("unsupported_sea_route", "%s<->%s" % [port_a, port_b])
    if not loc_set.has(port_a) or not loc_set.has(port_b):
        return _err("unknown_sea_port")

    var ab_key := "%s->%s" % [port_a, port_b]
    var ba_key := "%s->%s" % [port_b, port_a]
    if routes.has(ab_key) or routes.has(ba_key):
        return _err("sea_leg_in_land_routes")

    var period := SCHEDULE_PERIOD
    if sc.has("period"):
        if not _is_strict_int(sc["period"]) or int(sc["period"]) != SCHEDULE_PERIOD:
            return _err("invalid_sea_period")
        period = int(sc["period"])
    var sail_days := SAIL_DAYS
    if sc.has("sail_days"):
        if not _is_strict_int(sc["sail_days"]) or int(sc["sail_days"]) != SAIL_DAYS:
            return _err("invalid_sea_sail_days")
        sail_days = int(sc["sail_days"])
    var handle_days := HANDLE_DAYS
    if sc.has("handle_days"):
        if not _is_strict_int(sc["handle_days"]) or int(sc["handle_days"]) != HANDLE_DAYS:
            return _err("invalid_sea_handle_days")
        handle_days = int(sc["handle_days"])
    var capacity := DEFAULT_CAPACITY
    if sc.has("capacity"):
        if not _is_strict_int(sc["capacity"]) or int(sc["capacity"]) != DEFAULT_CAPACITY:
            return _err("invalid_sea_capacity")
        capacity = int(sc["capacity"])
    var rate := RATE_PER_SIZE_DAY
    if sc.has("rate_per_size_day"):
        if not _is_finite_num(sc["rate_per_size_day"]) or abs(float(sc["rate_per_size_day"]) - RATE_PER_SIZE_DAY) > EPS:
            return _err("invalid_sea_rate")
        rate = float(sc["rate_per_size_day"])

    return _ok({
        "sea": {
            "port_a": port_a,
            "port_b": port_b,
            "first_day": first_day,
            "period": period,
            "sail_days": sail_days,
            "handle_days": handle_days,
            "capacity": capacity,
            "rate_per_size_day": rate,
        }
    })


static func get_morning_events(sea_cfg: Dictionary, day: int) -> Array:
    var first_day: int = int(sea_cfg["first_day"])
    if day < first_day:
        return []
    var port_a: String = String(sea_cfg["port_a"])
    var port_b: String = String(sea_cfg["port_b"])
    var period: int = int(sea_cfg["period"])
    var sail_days: int = int(sea_cfg["sail_days"])
    var handle_days: int = int(sea_cfg["handle_days"])
    var rel: int = day - first_day
    var phase: int = rel % period
    var events := []

    # Spec §3 morning order: handling completion / arrival handling BEFORE departure.
    if phase == 0:
        if rel > 0:
            var prev_dep: int = day - period
            events.append({
                "action": "complete_handling",
                "sail_key": make_sail_key(port_b, port_a, prev_dep + 5),
                "from_port": port_b,
                "to_port": port_a,
                "arrival_port": port_a,
                "depart_day": prev_dep + 5,
                "arrival_day": day - handle_days,
                "release_day": day,
            })
        events.append({
            "action": "depart",
            "sail_key": make_sail_key(port_a, port_b, day),
            "from_port": port_a,
            "to_port": port_b,
            "depart_day": day,
            "cutoff_day": day - 1,
            "arrival_day": day + sail_days,
            "release_day": day + sail_days + handle_days,
        })
    elif phase == sail_days:
        var dep_a: int = day - sail_days
        events.append({
            "action": "arrive_handle",
            "sail_key": make_sail_key(port_a, port_b, dep_a),
            "from_port": port_a,
            "to_port": port_b,
            "arrival_port": port_b,
            "depart_day": dep_a,
            "arrival_day": day,
            "release_day": day + handle_days,
        })
    elif phase == sail_days + handle_days:
        var dep_a2: int = day - (sail_days + handle_days)
        events.append({
            "action": "complete_handling",
            "sail_key": make_sail_key(port_a, port_b, dep_a2),
            "from_port": port_a,
            "to_port": port_b,
            "arrival_port": port_b,
            "depart_day": dep_a2,
            "arrival_day": day - handle_days,
            "release_day": day,
        })
        events.append({
            "action": "depart",
            "sail_key": make_sail_key(port_b, port_a, day),
            "from_port": port_b,
            "to_port": port_a,
            "depart_day": day,
            "cutoff_day": day - 1,
            "arrival_day": day + sail_days,
            "release_day": day + sail_days + handle_days,
        })
    elif phase == (sail_days + handle_days) + sail_days:
        var dep_b: int = day - sail_days
        events.append({
            "action": "arrive_handle",
            "sail_key": make_sail_key(port_b, port_a, dep_b),
            "from_port": port_b,
            "to_port": port_a,
            "arrival_port": port_a,
            "depart_day": dep_b,
            "arrival_day": day,
            "release_day": day + handle_days,
        })
    return events


static func get_schedule_view(sea_cfg: Dictionary, from_day: int, count: int = 4) -> Array:
    var out := []
    if count <= 0:
        return out
    var first_day: int = int(sea_cfg["first_day"])
    var port_a: String = String(sea_cfg["port_a"])
    var port_b: String = String(sea_cfg["port_b"])
    var period: int = int(sea_cfg["period"])
    var sail_days: int = int(sea_cfg["sail_days"])
    var handle_days: int = int(sea_cfg["handle_days"])
    var cap: int = int(sea_cfg["capacity"])
    var rate: float = float(sea_cfg["rate_per_size_day"])
    var start_day: int = maxi(from_day, first_day)
    var rel: int = start_day - first_day
    var cycle: int = rel / period
    var d: int = first_day + cycle * period
    while out.size() < count:
        var dep_a := d
        if dep_a >= start_day:
            out.append({
                "sail_key": make_sail_key(port_a, port_b, dep_a),
                "from_port": port_a,
                "to_port": port_b,
                "depart_day": dep_a,
                "cutoff_day": dep_a - 1,
                "arrival_day": dep_a + sail_days,
                "release_day": dep_a + sail_days + handle_days,
                "capacity": cap,
                "rate_per_size_day": rate,
            })
        if out.size() >= count:
            break
        var dep_b := d + sail_days + handle_days
        if dep_b >= start_day:
            out.append({
                "sail_key": make_sail_key(port_b, port_a, dep_b),
                "from_port": port_b,
                "to_port": port_a,
                "depart_day": dep_b,
                "cutoff_day": dep_b - 1,
                "arrival_day": dep_b + sail_days,
                "release_day": dep_b + sail_days + handle_days,
                "capacity": cap,
                "rate_per_size_day": rate,
            })
        d += period
    return out


static func plan_stowage(
    waiting_items: Array,
    owner_cash_snapshot: Dictionary,
    product_sizes: Dictionary,
    capacity: int,
    sail_days: int = SAIL_DAYS,
    rate: float = RATE_PER_SIZE_DAY
) -> Dictionary:
    if capacity <= 0 or capacity > MAX_LOAD or sail_days <= 0 or not is_finite(rate) or rate < 0.0:
        return _err("invalid_stowage_params")
    var sorted := []
    for raw_it in waiting_items:
        if typeof(raw_it) != TYPE_DICTIONARY:
            return _err("invalid_waiting_item")
        sorted.append((raw_it as Dictionary).duplicate(true))
    sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
        var sa: int = int(a["sea_seq"])
        var sb: int = int(b["sea_seq"])
        if sa != sb:
            return sa < sb
        return String(a["item_id"]) < String(b["item_id"])
    )

    var rem_cap: int = capacity
    var total_load: int = 0
    var total_fee: float = 0.0
    var selected := []
    var skipped := []
    var leftovers := []
    var charges_by_owner := {}

    for it in sorted:
        var iid: String = String(it["item_id"])
        var lid: String = String(it["lot_id"])
        var oid: String = String(it["owner"])
        var pid: String = String(it["pid"])
        var qty: int = int(it["qty"])
        var seq: int = int(it["sea_seq"])
        if qty <= 0 or not owner_cash_snapshot.has(oid) or not product_sizes.has(pid):
            return _err("invalid_waiting_item_ref", iid)
        var sz: int = int(product_sizes[pid]["size"])
        if sz <= 0 or sz > capacity:
            return _err("item_size_exceeds_capacity", pid)
        var cash: float = float(owner_cash_snapshot[oid])
        if not is_finite(cash):
            return _err("invalid_owner_cash_snapshot", oid)
        if cash < -EPS:
            skipped.append({
                "item_id": iid,
                "lot_id": lid,
                "owner": oid,
                "pid": pid,
                "qty": qty,
                "sea_seq": seq,
                "reason": "owner_negative_cash",
            })
            continue
        if sz > rem_cap:
            skipped.append({
                "item_id": iid,
                "lot_id": lid,
                "owner": oid,
                "pid": pid,
                "qty": qty,
                "sea_seq": seq,
                "reason": "insufficient_remaining_capacity",
            })
            continue
        var max_fit: int = rem_cap / sz
        var take_qty: int = mini(qty, max_fit)
        var load_units: int = take_qty * sz
        var fee: float = calc_sea_fee(load_units, sail_days, rate)
        if not is_finite(fee):
            return _err("sea_fee_overflow", iid)
        rem_cap -= load_units
        total_load += load_units
        total_fee += fee
        charges_by_owner[oid] = float(charges_by_owner.get(oid, 0.0)) + fee
        selected.append({
            "item_id": iid,
            "lot_id": lid,
            "owner": oid,
            "pid": pid,
            "qty": take_qty,
            "size": sz,
            "load_units": load_units,
            "fee": fee,
            "sea_seq": seq,
        })
        if take_qty < qty:
            leftovers.append({
                "item_id": iid,
                "lot_id": lid,
                "owner": oid,
                "pid": pid,
                "leftover_qty": qty - take_qty,
                "sea_seq": seq,
            })

    return _ok({
        "capacity": capacity,
        "load_units": total_load,
        "remaining_capacity": rem_cap,
        "total_fee": total_fee,
        "selected": selected,
        "skipped": skipped,
        "leftovers": leftovers,
        "charges_by_owner": charges_by_owner,
    })
