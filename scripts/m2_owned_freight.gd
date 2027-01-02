extends RefCounted

# M2-1: Independent owned-freight consignment ledger (RefCounted).
# Does NOT touch world.gd, Finance, mr4_trade, mr5b_dispatch, or game saves.

const SCHEMA := "m2_owned_freight_v1"
const SCHEMA_VERSION := 1
const BASE_FEE := 3.0
const UNIT_DAY_FEE := 0.25
const EPS := 1e-7
const MAX_LOAD := 1000000000
const MAX_DAY := 10000000

const ITEM_STATES := ["owner_origin", "port_open", "reserved", "in_transit", "delivered"]
const TRIP_STATES := ["loading", "in_transit", "closed"]
const CONTRACT_STATES := ["reserved", "in_transit", "delivered"]

var _configured := false
var _initial_config := {}
var _initial_hash := ""
var _state := {}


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


static func _is_finite_nonneg(v: Variant) -> bool:
    var t := typeof(v)
    if t != TYPE_INT and t != TYPE_FLOAT:
        return false
    var f := float(v)
    if not is_finite(f):
        return false
    return f >= 0.0


static func _safe_mul_load(qty: int, size: int) -> int:
    if qty < 0 or size <= 0:
        return -1
    if qty > MAX_LOAD / size:
        return -1
    return qty * size


static func calc_reward(total_qty: int, size: int, days: int) -> float:
    var load_units := _safe_mul_load(total_qty, size)
    if load_units <= 0 or days <= 0:
        return NAN
    var val := BASE_FEE + UNIT_DAY_FEE * float(load_units) * float(days)
    if not is_finite(val):
        return NAN
    return val


static func _fmt_id(prefix: String, num: int) -> String:
    return "%s-%06d" % [prefix, num]


static func _post_group_key(owner_id: String, pid: String, port: String, destination: String, days: int) -> String:
    return "%s|%s|%s|%s|%d" % [owner_id, pid, port, destination, days]


static func _hash_dict(d: Dictionary) -> String:
    return JSON.stringify(d, "", true, true).sha256_text()


static func _validate_and_normalize_config(config: Variant) -> Dictionary:
    if typeof(config) != TYPE_DICTIONARY:
        return _err("invalid_config_type")
    var cfg: Dictionary = config
    var req_keys := ["locations", "routes", "products", "owners", "carriers", "lots"]
    for k in req_keys:
        if not cfg.has(k):
            return _err("missing_config_key", k)

    var init_day := 0
    if cfg.has("day"):
        if not _is_strict_int(cfg["day"]) or int(cfg["day"]) < 0 or int(cfg["day"]) > MAX_DAY:
            return _err("invalid_day")
        init_day = int(cfg["day"])

    if typeof(cfg["locations"]) != TYPE_ARRAY or (cfg["locations"] as Array).is_empty():
        return _err("invalid_locations")
    var locations := []
    var loc_set := {}
    for raw_loc in cfg["locations"]:
        if not _is_nonempty_str(raw_loc):
            return _err("invalid_location_id")
        var loc := String(raw_loc)
        if loc_set.has(loc):
            return _err("duplicate_location", loc)
        loc_set[loc] = true
        locations.append(loc)
    locations.sort()

    if typeof(cfg["routes"]) != TYPE_ARRAY or (cfg["routes"] as Array).is_empty():
        return _err("invalid_routes")
    var routes := {}
    for raw_r in cfg["routes"]:
        if typeof(raw_r) != TYPE_DICTIONARY:
            return _err("invalid_route_entry")
        var r: Dictionary = raw_r
        if not r.has("from") or not r.has("to") or not r.has("days"):
            return _err("missing_route_field")
        if not _is_nonempty_str(r["from"]) or not _is_nonempty_str(r["to"]):
            return _err("invalid_route_endpoint")
        var src := String(r["from"])
        var dst := String(r["to"])
        if not loc_set.has(src) or not loc_set.has(dst):
            return _err("unknown_route_location")
        if src == dst:
            return _err("self_route", src)
        if not _is_strict_int(r["days"]) or int(r["days"]) <= 0 or int(r["days"]) > MAX_DAY:
            return _err("invalid_route_days")
        var rkey := "%s->%s" % [src, dst]
        if routes.has(rkey):
            return _err("duplicate_route", rkey)
        routes[rkey] = int(r["days"])

    if typeof(cfg["products"]) != TYPE_DICTIONARY or (cfg["products"] as Dictionary).is_empty():
        return _err("invalid_products")
    var products := {}
    for raw_pid in (cfg["products"] as Dictionary).keys():
        if not _is_nonempty_str(raw_pid):
            return _err("invalid_product_id")
        var pid := String(raw_pid)
        var pdef: Variant = cfg["products"][raw_pid]
        if typeof(pdef) != TYPE_DICTIONARY or not (pdef as Dictionary).has("size"):
            return _err("invalid_product_def", pid)
        var sz: Variant = (pdef as Dictionary)["size"]
        if not _is_strict_int(sz) or int(sz) <= 0 or int(sz) > MAX_LOAD:
            return _err("invalid_product_size", pid)
        products[pid] = {"size": int(sz)}

    if typeof(cfg["owners"]) != TYPE_DICTIONARY or (cfg["owners"] as Dictionary).is_empty():
        return _err("invalid_owners")
    var owners := {}
    for raw_oid in (cfg["owners"] as Dictionary).keys():
        if not _is_nonempty_str(raw_oid):
            return _err("invalid_owner_id")
        var oid := String(raw_oid)
        var cash_v: Variant = cfg["owners"][raw_oid]
        if not _is_finite_nonneg(cash_v):
            return _err("invalid_owner_cash", oid)
        owners[oid] = float(cash_v)

    if typeof(cfg["carriers"]) != TYPE_DICTIONARY or (cfg["carriers"] as Dictionary).is_empty():
        return _err("invalid_carriers")
    var carriers := {}
    for raw_cid in (cfg["carriers"] as Dictionary).keys():
        if not _is_nonempty_str(raw_cid):
            return _err("invalid_carrier_id")
        var cid := String(raw_cid)
        if owners.has(cid):
            return _err("account_id_collision", cid)
        var cdef: Variant = cfg["carriers"][raw_cid]
        if typeof(cdef) != TYPE_DICTIONARY:
            return _err("invalid_carrier_def", cid)
        var cd: Dictionary = cdef
        if not cd.has("cash") or not cd.has("capacity"):
            return _err("missing_carrier_field", cid)
        if not _is_finite_nonneg(cd["cash"]):
            return _err("invalid_carrier_cash", cid)
        if not _is_strict_int(cd["capacity"]) or int(cd["capacity"]) <= 0 or int(cd["capacity"]) > MAX_LOAD:
            return _err("invalid_carrier_capacity", cid)
        var ext_load := 0
        if cd.has("external_load"):
            if not _is_strict_int(cd["external_load"]) or int(cd["external_load"]) < 0:
                return _err("invalid_carrier_external_load", cid)
            ext_load = int(cd["external_load"])
        if ext_load > int(cd["capacity"]):
            return _err("carrier_external_overload", cid)
        carriers[cid] = {
            "cash": float(cd["cash"]),
            "capacity": int(cd["capacity"]),
            "external_load": ext_load,
        }

    if typeof(cfg["lots"]) != TYPE_ARRAY:
        return _err("invalid_lots")
    var lots := []
    var lot_ids := {}
    for raw_lot in cfg["lots"]:
        if typeof(raw_lot) != TYPE_DICTIONARY:
            return _err("invalid_lot_entry")
        var l: Dictionary = raw_lot
        for lk in ["lot_id", "owner", "pid", "qty", "cost_total", "location", "origin", "port", "destination"]:
            if not l.has(lk):
                return _err("missing_lot_field", lk)
        if not _is_nonempty_str(l["lot_id"]):
            return _err("invalid_lot_id")
        var lid := String(l["lot_id"])
        if lot_ids.has(lid):
            return _err("duplicate_lot_id", lid)
        lot_ids[lid] = true
        if not _is_nonempty_str(l["owner"]) or not owners.has(String(l["owner"])):
            return _err("unknown_lot_owner", lid)
        if not _is_nonempty_str(l["pid"]) or not products.has(String(l["pid"])):
            return _err("unknown_lot_product", lid)
        if not _is_strict_int(l["qty"]) or int(l["qty"]) <= 0:
            return _err("invalid_lot_qty", lid)
        var p_size: int = products[String(l["pid"])]["size"]
        if _safe_mul_load(int(l["qty"]), p_size) <= 0:
            return _err("load_overflow", lid)
        if not _is_finite_nonneg(l["cost_total"]):
            return _err("invalid_lot_cost", lid)
        var paid_f := 0.0
        if l.has("paid_freight"):
            if not _is_finite_nonneg(l["paid_freight"]):
                return _err("invalid_lot_paid_freight", lid)
            paid_f = float(l["paid_freight"])
        for loc_field in ["location", "origin", "port", "destination"]:
            if not _is_nonempty_str(l[loc_field]) or not loc_set.has(String(l[loc_field])):
                return _err("unknown_lot_location", loc_field)
        var orig := String(l["origin"])
        var port := String(l["port"])
        var dst := String(l["destination"])
        var cur_loc := String(l["location"])
        if cur_loc != orig and cur_loc != port:
            return _err("invalid_initial_lot_location", lid)
        if port == dst:
            return _err("self_route_waybill", lid)
        var rkey := "%s->%s" % [port, dst]
        if not routes.has(rkey):
            return _err("missing_waybill_route", rkey)
        var avail_day := init_day
        if l.has("available_day"):
            if not _is_strict_int(l["available_day"]) or int(l["available_day"]) < 0 or int(l["available_day"]) > MAX_DAY:
                return _err("invalid_lot_available_day", lid)
            avail_day = int(l["available_day"])
        lots.append({
            "lot_id": lid,
            "owner": String(l["owner"]),
            "pid": String(l["pid"]),
            "qty": int(l["qty"]),
            "cost_total": float(l["cost_total"]),
            "paid_freight": paid_f,
            "location": cur_loc,
            "origin": orig,
            "port": port,
            "destination": dst,
            "available_day": avail_day,
        })

    lots.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
        return String(a["lot_id"]) < String(b["lot_id"])
    )

    var normalized := {
        "schema": SCHEMA,
        "schema_version": SCHEMA_VERSION,
        "day": init_day,
        "locations": locations,
        "routes": routes,
        "products": products,
        "owners": owners,
        "carriers": carriers,
        "lots": lots,
    }
    return _ok({"config": normalized})


func configure(config: Variant) -> Dictionary:
    if _configured:
        return _err("already_initialized")
    var check := _validate_and_normalize_config(config)
    if not check["ok"]:
        return check
    var norm: Dictionary = check["config"]
    var st := {
        "version": 0,
        "day": int(norm["day"]),
        "owners": (norm["owners"] as Dictionary).duplicate(true),
        "carriers": (norm["carriers"] as Dictionary).duplicate(true),
        "lots": {},
        "items": {},
        "posts": {},
        "post_keys": {},
        "trips": {},
        "contracts": {},
        "op_log": {},
        "history": [],
        "counters": {
            "next_item_id": 1,
            "next_post_id": 1,
            "next_contract_id": 1,
            "next_trip_id": 1,
            "next_seq": 1,
            "next_event_id": 1,
            "next_branch": {},
        },
    }
    for l in norm["lots"]:
        var lid: String = l["lot_id"]
        st["lots"][lid] = {
            "lot_id": lid,
            "owner": l["owner"],
            "pid": l["pid"],
            "initial_qty": int(l["qty"]),
            "initial_cost_total": float(l["cost_total"]),
            "initial_paid_freight": float(l["paid_freight"]),
            "initial_location": l["location"],
            "origin": l["origin"],
            "port": l["port"],
            "destination": l["destination"],
            "available_day": int(l["available_day"]),
        }
        var item_id := _fmt_id("IT", int(st["counters"]["next_item_id"]))
        st["counters"]["next_item_id"] = int(st["counters"]["next_item_id"]) + 1
        st["items"][item_id] = {
            "item_id": item_id,
            "lot_id": lid,
            "branch_id": 1,
            "state": "owner_origin",
            "location": l["location"],
            "carrier_id": "",
            "qty": int(l["qty"]),
            "cost_total": float(l["cost_total"]),
            "paid_freight": float(l["paid_freight"]),
            "seq": 0,
            "available_day": int(l["available_day"]),
            "post_id": "",
            "contract_id": "",
            "trip_id": "",
        }
        st["counters"]["next_branch"][lid] = 2

    var inv := _verify_state(st, norm)
    if not inv["ok"]:
        return inv
    _initial_config = norm.duplicate(true)
    _initial_hash = _hash_dict(_initial_config)
    _state = st
    _configured = true
    return _ok({"version": int(_state["version"]), "initial_hash": _initial_hash})


func is_configured() -> bool:
    return _configured


func _clone_state() -> Dictionary:
    return _state.duplicate(true)


func _commit_candidate(cand: Dictionary, op_id: String, payload_hash: String, day: int, event_type: String, event_data: Dictionary, result_data: Dictionary) -> Dictionary:
    cand["version"] = int(cand["version"]) + 1
    cand["day"] = day
    var ev_num: int = int(cand["counters"]["next_event_id"])
    cand["counters"]["next_event_id"] = ev_num + 1
    var ev_id := _fmt_id("EV", ev_num)
    var ev := {
        "event_id": ev_id,
        "op_id": op_id,
        "type": event_type,
        "day": day,
        "version": int(cand["version"]),
        "data": event_data.duplicate(true),
    }
    cand["history"].append(ev)
    var final_res := _ok(result_data)
    final_res["version"] = int(cand["version"])
    final_res["event_id"] = ev_id
    final_res["replayed"] = false
    cand["op_log"][op_id] = {
        "payload_hash": payload_hash,
        "result": final_res.duplicate(true),
    }
    var inv := _verify_state(cand, _initial_config)
    if not inv["ok"]:
        return inv
    _state = cand
    return final_res.duplicate(true)


func _check_op_prelude(op_id: Variant, expected_version: Variant, day: Variant, payload_hash: String) -> Dictionary:
    if not _configured:
        return _err("not_initialized")
    if not _is_nonempty_str(op_id):
        return _err("invalid_op_id")
    var oid := String(op_id)
    if _state["op_log"].has(oid):
        var entry: Dictionary = _state["op_log"][oid]
        if String(entry["payload_hash"]) == payload_hash:
            var replay: Dictionary = (entry["result"] as Dictionary).duplicate(true)
            replay["replayed"] = true
            return {"status": "replay", "result": replay}
        return _err("op_id_conflict", oid)
    if not _is_strict_int(expected_version) or int(expected_version) != int(_state["version"]):
        return _err("stale_version")
    if not _is_strict_int(day) or int(day) < int(_state["day"]) or int(day) > MAX_DAY:
        return _err("date_reversal")
    return {"status": "proceed"}


func _sorted_open_items(st: Dictionary, post_id: String, day: int) -> Array:
    var out := []
    for iid in st["items"].keys():
        var it: Dictionary = st["items"][iid]
        if it["post_id"] == post_id and it["state"] == "port_open" and int(it["available_day"]) <= day:
            out.append(it)
    out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
        if int(a["seq"]) != int(b["seq"]):
            return int(a["seq"]) < int(b["seq"])
        return String(a["item_id"]) < String(b["item_id"])
    )
    return out


func _split_item(st: Dictionary, item_id: String, take_qty: int) -> Dictionary:
    var it: Dictionary = st["items"][item_id]
    var cur_qty: int = int(it["qty"])
    if take_qty <= 0 or take_qty > cur_qty:
        return _err("invalid_split_qty")
    if take_qty == cur_qty:
        return _ok({"take_id": item_id, "rem_id": ""})
    var lid: String = it["lot_id"]
    var cur_cost: float = float(it["cost_total"])
    var cur_freight: float = float(it["paid_freight"])
    var take_cost: float = cur_cost * float(take_qty) / float(cur_qty)
    var rem_cost: float = cur_cost - take_cost
    var take_freight: float = cur_freight * float(take_qty) / float(cur_qty)
    var rem_freight: float = cur_freight - take_freight

    var next_id_num: int = int(st["counters"]["next_item_id"])
    var take_id := _fmt_id("IT", next_id_num)
    var rem_id := _fmt_id("IT", next_id_num + 1)
    st["counters"]["next_item_id"] = next_id_num + 2
    var next_br: int = int(st["counters"]["next_branch"][lid])
    st["counters"]["next_branch"][lid] = next_br + 2

    var take_it := it.duplicate(true)
    take_it["item_id"] = take_id
    take_it["branch_id"] = next_br
    take_it["qty"] = take_qty
    take_it["cost_total"] = take_cost
    take_it["paid_freight"] = take_freight

    var rem_it := it.duplicate(true)
    rem_it["item_id"] = rem_id
    rem_it["branch_id"] = next_br + 1
    rem_it["qty"] = cur_qty - take_qty
    rem_it["cost_total"] = rem_cost
    rem_it["paid_freight"] = rem_freight

    # Erase parent before adding children so parent is never counted as active stock.
    st["items"].erase(item_id)
    st["items"][take_id] = take_it
    st["items"][rem_id] = rem_it
    return _ok({"take_id": take_id, "rem_id": rem_id})


func deposit(op_id: Variant, expected_version: Variant, day: Variant, owner_id: Variant, lot_id: Variant, qty: Variant, ready_day: Variant = -1, fault: String = "") -> Dictionary:
    var p_dict := {
        "op": "deposit",
        "day": day,
        "owner_id": owner_id,
        "lot_id": lot_id,
        "qty": qty,
        "ready_day": ready_day,
    }
    var p_hash := _hash_dict(p_dict)
    var pre := _check_op_prelude(op_id, expected_version, day, p_hash)
    if pre.has("ok") and not pre["ok"]:
        return pre
    if pre.get("status") == "replay":
        return pre["result"]

    if not _is_nonempty_str(owner_id) or not _is_nonempty_str(lot_id):
        return _err("invalid_id")
    if not _is_strict_int(qty) or int(qty) <= 0:
        return _err("invalid_qty")
    if not _is_strict_int(ready_day) or int(ready_day) < -1 or int(ready_day) > MAX_DAY:
        return _err("invalid_ready_day")

    var oid := String(owner_id)
    var lid := String(lot_id)
    var req_qty := int(qty)
    var cur_day := int(day)
    if not _state["lots"].has(lid):
        return _err("unknown_lot", lid)
    var lot: Dictionary = _state["lots"][lid]
    if String(lot["owner"]) != oid:
        return _err("wrong_owner", oid)

    var eff_avail := int(lot["available_day"])
    if int(ready_day) >= 0 and int(ready_day) > eff_avail:
        eff_avail = int(ready_day)

    var cand := _clone_state()
    var origin_items := []
    for iid in cand["items"].keys():
        var it: Dictionary = cand["items"][iid]
        if it["lot_id"] == lid and it["state"] == "owner_origin":
            origin_items.append(it)
    origin_items.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
        return String(a["item_id"]) < String(b["item_id"])
    )
    var avail_qty := 0
    for it in origin_items:
        avail_qty += int(it["qty"])
    if req_qty > avail_qty:
        return _err("insufficient_owner_stock", lid)

    var port: String = lot["port"]
    var dst: String = lot["destination"]
    var pid: String = lot["pid"]
    var rkey := "%s->%s" % [port, dst]
    var days: int = int(_initial_config["routes"][rkey])
    var pkey := _post_group_key(oid, pid, port, dst, days)
    var post_id := ""
    if cand["post_keys"].has(pkey):
        post_id = String(cand["post_keys"][pkey])
    else:
        var pnum: int = int(cand["counters"]["next_post_id"])
        cand["counters"]["next_post_id"] = pnum + 1
        post_id = _fmt_id("POST", pnum)
        cand["post_keys"][pkey] = post_id
        cand["posts"][post_id] = {
            "post_id": post_id,
            "group_key": pkey,
            "owner": oid,
            "pid": pid,
            "port": port,
            "destination": dst,
            "days": days,
        }

    var seq_num: int = int(cand["counters"]["next_seq"])
    cand["counters"]["next_seq"] = seq_num + 1
    var rem_to_take := req_qty
    var moved_ids := []
    for it in origin_items:
        if rem_to_take <= 0:
            break
        var take := mini(rem_to_take, int(it["qty"]))
        var sp := _split_item(cand, String(it["item_id"]), take)
        if not sp["ok"]:
            return sp
        var tid: String = sp["take_id"]
        var tit: Dictionary = cand["items"][tid]
        tit["state"] = "port_open"
        tit["location"] = port
        tit["seq"] = seq_num
        tit["available_day"] = eff_avail
        tit["post_id"] = post_id
        moved_ids.append(tid)
        rem_to_take -= take

    if not fault.is_empty():
        return _err("fault_injected", fault)

    return _commit_candidate(
        cand,
        String(op_id),
        p_hash,
        cur_day,
        "deposit",
        {
            "owner": oid,
            "lot_id": lid,
            "post_id": post_id,
            "qty": req_qty,
            "seq": seq_num,
            "available_day": eff_avail,
            "item_ids": moved_ids,
        },
        {
            "post_id": post_id,
            "lot_id": lid,
            "qty": req_qty,
            "seq": seq_num,
            "available_day": eff_avail,
            "item_ids": moved_ids,
        }
    )


func accept(op_id: Variant, expected_version: Variant, day: Variant, carrier_id: Variant, post_id: Variant, qty: Variant, trip_id: Variant = "", fault: String = "") -> Dictionary:
    var p_dict := {
        "op": "accept",
        "day": day,
        "carrier_id": carrier_id,
        "post_id": post_id,
        "qty": qty,
        "trip_id": trip_id,
    }
    var p_hash := _hash_dict(p_dict)
    var pre := _check_op_prelude(op_id, expected_version, day, p_hash)
    if pre.has("ok") and not pre["ok"]:
        return pre
    if pre.get("status") == "replay":
        return pre["result"]

    if not _is_nonempty_str(carrier_id) or not _is_nonempty_str(post_id):
        return _err("invalid_id")
    if typeof(trip_id) != TYPE_STRING:
        return _err("invalid_trip_id")
    if not _is_strict_int(qty) or int(qty) <= 0:
        return _err("invalid_qty")

    var cid := String(carrier_id)
    var pid_post := String(post_id)
    var req_qty := int(qty)
    var cur_day := int(day)
    var req_trip_id := String(trip_id)

    if not _state["carriers"].has(cid):
        return _err("unknown_carrier", cid)
    if not _state["posts"].has(pid_post):
        return _err("unknown_post", pid_post)

    var cand := _clone_state()
    var post: Dictionary = cand["posts"][pid_post]
    var oid: String = post["owner"]
    var prod_id: String = post["pid"]
    var port: String = post["port"]
    var dst: String = post["destination"]
    var days: int = int(post["days"])
    var size: int = int(_initial_config["products"][prod_id]["size"])
    var add_load := _safe_mul_load(req_qty, size)
    if add_load <= 0:
        return _err("load_overflow")

    var active_tid := _find_active_trip(cand, cid)
    var use_tid := req_trip_id
    var created_trip := false
    if use_tid.is_empty():
        if not active_tid.is_empty():
            return _err("carrier_busy", active_tid)
        var tnum: int = int(cand["counters"]["next_trip_id"])
        cand["counters"]["next_trip_id"] = tnum + 1
        use_tid = _fmt_id("TR", tnum)
        cand["trips"][use_tid] = {
            "trip_id": use_tid,
            "carrier_id": cid,
            "port": port,
            "destination": dst,
            "days": days,
            "state": "loading",
            "depart_day": -1,
            "eta": -1,
            "closed_day": -1,
            "contract_ids": [],
        }
        created_trip = true
    else:
        if not cand["trips"].has(use_tid):
            return _err("unknown_trip", use_tid)
        var tr: Dictionary = cand["trips"][use_tid]
        if String(tr["carrier_id"]) != cid:
            return _err("wrong_carrier_for_trip", use_tid)
        if String(tr["state"]) != "loading":
            return _err("trip_not_loading", use_tid)
        if String(tr["port"]) != port or String(tr["destination"]) != dst or int(tr["days"]) != days:
            return _err("trip_route_mismatch", use_tid)
        if not active_tid.is_empty() and active_tid != use_tid:
            return _err("carrier_busy", active_tid)

    var open_items := _sorted_open_items(cand, pid_post, cur_day)
    var eligible_qty := 0
    for it in open_items:
        eligible_qty += int(it["qty"])
    if req_qty > eligible_qty:
        return _err("insufficient_eligible_qty", pid_post)

    var trip_load := _calc_trip_load(cand, use_tid)
    if trip_load < 0:
        return _err("load_overflow")
    var carrier: Dictionary = cand["carriers"][cid]
    var used_after := int(carrier["external_load"]) + trip_load + add_load
    if used_after > int(carrier["capacity"]):
        return _err("over_capacity", cid)

    var existing_ctid := ""
    for ctid in cand["trips"][use_tid]["contract_ids"]:
        var ct: Dictionary = cand["contracts"][ctid]
        if String(ct["post_id"]) == pid_post and String(ct["state"]) == "reserved":
            existing_ctid = String(ctid)
            break

    var prev_qty := 0
    var prev_escrow := 0.0
    if not existing_ctid.is_empty():
        prev_qty = int(cand["contracts"][existing_ctid]["qty"])
        prev_escrow = float(cand["contracts"][existing_ctid]["escrow_amount"])
    var new_total_reward := calc_reward(prev_qty + req_qty, size, days)
    if not is_finite(new_total_reward):
        return _err("reward_overflow")
    var delta_reward := new_total_reward - prev_escrow
    if delta_reward < -EPS:
        return _err("negative_delta_reward")
    if delta_reward < 0.0:
        delta_reward = 0.0

    var avail_cash: float = float(cand["owners"][oid])
    if avail_cash + 1e-12 < delta_reward:
        return _err("insufficient_owner_cash", oid)

    var use_ctid := existing_ctid
    var created_contract := false
    if use_ctid.is_empty():
        var cnum: int = int(cand["counters"]["next_contract_id"])
        cand["counters"]["next_contract_id"] = cnum + 1
        use_ctid = _fmt_id("CT", cnum)
        cand["contracts"][use_ctid] = {
            "contract_id": use_ctid,
            "trip_id": use_tid,
            "post_id": pid_post,
            "owner": oid,
            "carrier_id": cid,
            "pid": prod_id,
            "port": port,
            "destination": dst,
            "days": days,
            "size": size,
            "qty": 0,
            "total_reward": 0.0,
            "escrow_amount": 0.0,
            "paid_amount": 0.0,
            "state": "reserved",
            "depart_day": -1,
            "eta": -1,
            "delivered_day": -1,
            "item_ids": [],
            "lot_freight": {},
        }
        cand["trips"][use_tid]["contract_ids"].append(use_ctid)
        created_contract = true

    var rem := req_qty
    var reserved_ids := []
    for it in open_items:
        if rem <= 0:
            break
        var take := mini(rem, int(it["qty"]))
        var sp := _split_item(cand, String(it["item_id"]), take)
        if not sp["ok"]:
            return sp
        var tid_item: String = sp["take_id"]
        var tit: Dictionary = cand["items"][tid_item]
        tit["state"] = "reserved"
        tit["location"] = port
        tit["carrier_id"] = cid
        tit["contract_id"] = use_ctid
        tit["trip_id"] = use_tid
        cand["contracts"][use_ctid]["item_ids"].append(tid_item)
        reserved_ids.append(tid_item)
        rem -= take

    var next_owner_cash := avail_cash - delta_reward
    if next_owner_cash < 0.0 and next_owner_cash >= -1e-12:
        next_owner_cash = 0.0
    cand["owners"][oid] = next_owner_cash
    cand["contracts"][use_ctid]["qty"] = prev_qty + req_qty
    cand["contracts"][use_ctid]["total_reward"] = new_total_reward
    cand["contracts"][use_ctid]["escrow_amount"] = prev_escrow + delta_reward

    if not fault.is_empty():
        return _err("fault_injected", fault)

    return _commit_candidate(
        cand,
        String(op_id),
        p_hash,
        cur_day,
        "accept",
        {
            "carrier_id": cid,
            "post_id": pid_post,
            "trip_id": use_tid,
            "contract_id": use_ctid,
            "qty": req_qty,
            "delta_reward": delta_reward,
            "total_reward": new_total_reward,
            "item_ids": reserved_ids,
            "created_trip": created_trip,
            "created_contract": created_contract,
        },
        {
            "trip_id": use_tid,
            "contract_id": use_ctid,
            "qty": req_qty,
            "contract_qty": prev_qty + req_qty,
            "delta_reward": delta_reward,
            "total_reward": new_total_reward,
            "item_ids": reserved_ids,
        }
    )


func depart(op_id: Variant, expected_version: Variant, day: Variant, carrier_id: Variant, trip_id: Variant, fault: String = "") -> Dictionary:
    var p_dict := {
        "op": "depart",
        "day": day,
        "carrier_id": carrier_id,
        "trip_id": trip_id,
    }
    var p_hash := _hash_dict(p_dict)
    var pre := _check_op_prelude(op_id, expected_version, day, p_hash)
    if pre.has("ok") and not pre["ok"]:
        return pre
    if pre.get("status") == "replay":
        return pre["result"]

    if not _is_nonempty_str(carrier_id) or not _is_nonempty_str(trip_id):
        return _err("invalid_id")
    var cid := String(carrier_id)
    var use_tid := String(trip_id)
    var cur_day := int(day)
    if not _state["carriers"].has(cid):
        return _err("unknown_carrier", cid)
    if not _state["trips"].has(use_tid):
        return _err("unknown_trip", use_tid)

    var cand := _clone_state()
    var tr: Dictionary = cand["trips"][use_tid]
    if String(tr["carrier_id"]) != cid:
        return _err("wrong_carrier_for_trip", use_tid)
    if String(tr["state"]) != "loading":
        return _err("trip_not_loading", use_tid)
    if (tr["contract_ids"] as Array).is_empty():
        return _err("empty_trip", use_tid)

    var eta := cur_day + int(tr["days"])
    tr["state"] = "in_transit"
    tr["depart_day"] = cur_day
    tr["eta"] = eta

    var moved_contracts := []
    var moved_items := []
    for ctid in tr["contract_ids"]:
        var ct: Dictionary = cand["contracts"][ctid]
        ct["state"] = "in_transit"
        ct["depart_day"] = cur_day
        ct["eta"] = eta
        moved_contracts.append(String(ctid))
        for iid in ct["item_ids"]:
            var it: Dictionary = cand["items"][iid]
            it["state"] = "in_transit"
            it["location"] = cid
            it["carrier_id"] = cid
            moved_items.append(String(iid))

    if not fault.is_empty():
        return _err("fault_injected", fault)

    return _commit_candidate(
        cand,
        String(op_id),
        p_hash,
        cur_day,
        "depart",
        {
            "carrier_id": cid,
            "trip_id": use_tid,
            "depart_day": cur_day,
            "eta": eta,
            "contract_ids": moved_contracts,
            "item_ids": moved_items,
        },
        {
            "trip_id": use_tid,
            "depart_day": cur_day,
            "eta": eta,
            "contract_ids": moved_contracts,
            "item_ids": moved_items,
        }
    )


func deliver(op_id: Variant, expected_version: Variant, day: Variant, carrier_id: Variant, contract_id: Variant, location: Variant = "", fault: String = "") -> Dictionary:
    var p_dict := {
        "op": "deliver",
        "day": day,
        "carrier_id": carrier_id,
        "contract_id": contract_id,
        "location": location,
    }
    var p_hash := _hash_dict(p_dict)
    var pre := _check_op_prelude(op_id, expected_version, day, p_hash)
    if pre.has("ok") and not pre["ok"]:
        return pre
    if pre.get("status") == "replay":
        return pre["result"]

    if not _is_nonempty_str(carrier_id) or not _is_nonempty_str(contract_id):
        return _err("invalid_id")
    if typeof(location) != TYPE_STRING:
        return _err("invalid_location")
    var cid := String(carrier_id)
    var ctid := String(contract_id)
    var cur_day := int(day)
    var req_loc := String(location)

    if not _state["carriers"].has(cid):
        return _err("unknown_carrier", cid)
    if not _state["contracts"].has(ctid):
        return _err("unknown_contract", ctid)

    var cand := _clone_state()
    var ct: Dictionary = cand["contracts"][ctid]
    if String(ct["carrier_id"]) != cid:
        return _err("wrong_carrier_for_contract", ctid)
    if String(ct["state"]) != "in_transit":
        return _err("contract_not_in_transit", ctid)
    var dst: String = ct["destination"]
    if not req_loc.is_empty() and req_loc != dst:
        return _err("wrong_destination", req_loc)

    var tr: Dictionary = cand["trips"][ct["trip_id"]]
    if String(tr["state"]) != "in_transit":
        return _err("trip_not_in_transit", String(ct["trip_id"]))
    if cur_day < int(tr["eta"]):
        return _err("before_eta", ctid)

    var sorted_ids := []
    for iid in ct["item_ids"]:
        sorted_ids.append(cand["items"][iid])
    sorted_ids.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
        if int(a["seq"]) != int(b["seq"]):
            return int(a["seq"]) < int(b["seq"])
        return String(a["item_id"]) < String(b["item_id"])
    )

    var payout: float = float(ct["escrow_amount"])
    var total_q: int = int(ct["qty"])
    var allocated_sum := 0.0
    var lot_freight := {}
    var delivered_ids := []
    for idx in range(sorted_ids.size()):
        var it: Dictionary = sorted_ids[idx]
        var share := 0.0
        if idx == sorted_ids.size() - 1:
            share = payout - allocated_sum
        else:
            share = payout * float(int(it["qty"])) / float(total_q)
            allocated_sum += share
        it["paid_freight"] = float(it["paid_freight"]) + share
        it["state"] = "delivered"
        it["location"] = dst
        it["carrier_id"] = ""
        it["contract_id"] = ""
        it["trip_id"] = ""
        var lid: String = it["lot_id"]
        lot_freight[lid] = float(lot_freight.get(lid, 0.0)) + share
        delivered_ids.append(String(it["item_id"]))

    ct["escrow_amount"] = 0.0
    ct["paid_amount"] = payout
    ct["state"] = "delivered"
    ct["delivered_day"] = cur_day
    ct["lot_freight"] = lot_freight
    cand["carriers"][cid]["cash"] = float(cand["carriers"][cid]["cash"]) + payout

    var all_done := true
    for other_ctid in tr["contract_ids"]:
        if String(cand["contracts"][other_ctid]["state"]) != "delivered":
            all_done = false
            break
    if all_done:
        tr["state"] = "closed"
        tr["closed_day"] = cur_day

    if not fault.is_empty():
        return _err("fault_injected", fault)

    return _commit_candidate(
        cand,
        String(op_id),
        p_hash,
        cur_day,
        "deliver",
        {
            "carrier_id": cid,
            "contract_id": ctid,
            "trip_id": String(ct["trip_id"]),
            "destination": dst,
            "qty": total_q,
            "paid_amount": payout,
            "item_ids": delivered_ids,
            "trip_closed": all_done,
            "lot_freight": lot_freight,
        },
        {
            "contract_id": ctid,
            "trip_id": String(ct["trip_id"]),
            "destination": dst,
            "qty": total_q,
            "paid_amount": payout,
            "item_ids": delivered_ids,
            "trip_closed": all_done,
        }
    )


func get_owner_cash(owner_id: String) -> float:
    if not _configured or not _state["owners"].has(owner_id):
        return NAN
    return float(_state["owners"][owner_id])


func get_carrier_cash(carrier_id: String) -> float:
    if not _configured or not _state["carriers"].has(carrier_id):
        return NAN
    return float(_state["carriers"][carrier_id]["cash"])


func get_escrow_total() -> float:
    if not _configured:
        return NAN
    var total := 0.0
    for cid in _state["contracts"].keys():
        total += float(_state["contracts"][cid]["escrow_amount"])
    return total


func get_sellable_qty(owner_id: String, location: String, pid: String) -> int:
    if not _configured:
        return 0
    var qty := 0
    for iid in _state["items"].keys():
        var it: Dictionary = _state["items"][iid]
        var st_name: String = it["state"]
        if st_name != "owner_origin" and st_name != "delivered":
            continue
        var lot: Dictionary = _state["lots"][it["lot_id"]]
        if String(lot["owner"]) == owner_id and String(lot["pid"]) == pid and String(it["location"]) == location:
            qty += int(it["qty"])
    return qty


func get_location_summary(pid_filter: String = "") -> Dictionary:
    if not _configured:
        return _err("not_initialized")
    var by_state := {}
    var by_location := {}
    var total_qty := 0
    var total_cost := 0.0
    var total_paid_freight := 0.0
    for iid in _state["items"].keys():
        var it: Dictionary = _state["items"][iid]
        var lot: Dictionary = _state["lots"][it["lot_id"]]
        var pid: String = lot["pid"]
        if not pid_filter.is_empty() and pid != pid_filter:
            continue
        var sname: String = it["state"]
        var loc: String = it["location"]
        var q: int = int(it["qty"])
        by_state[sname] = int(by_state.get(sname, 0)) + q
        var lkey := "%s|%s|%s|%s" % [lot["owner"], pid, loc, sname]
        by_location[lkey] = int(by_location.get(lkey, 0)) + q
        total_qty += q
        total_cost += float(it["cost_total"])
        total_paid_freight += float(it["paid_freight"])
    return _ok({
        "version": int(_state["version"]),
        "day": int(_state["day"]),
        "total_qty": total_qty,
        "total_cost": total_cost,
        "total_paid_freight": total_paid_freight,
        "by_state": by_state,
        "by_location": by_location,
    })


func get_post_quote(post_id: String, day: int, carrier_id: String = "", req_qty: int = 0, trip_id: String = "") -> Dictionary:
    if not _configured:
        return _err("not_initialized")
    if not _state["posts"].has(post_id):
        return _err("unknown_post", post_id)
    var post: Dictionary = _state["posts"][post_id]
    var oid: String = post["owner"]
    var pid: String = post["pid"]
    var days: int = int(post["days"])
    var size: int = int(_initial_config["products"][pid]["size"])
    var open_qty := 0
    var eligible_qty := 0
    var reserved_qty := 0
    var in_transit_qty := 0
    var delivered_qty := 0
    for iid in _state["items"].keys():
        var it: Dictionary = _state["items"][iid]
        if String(it["post_id"]) != post_id:
            continue
        var sname: String = it["state"]
        var q: int = int(it["qty"])
        if sname == "port_open":
            open_qty += q
            if int(it["available_day"]) <= day:
                eligible_qty += q
        elif sname == "reserved":
            reserved_qty += q
        elif sname == "in_transit":
            in_transit_qty += q
        elif sname == "delivered":
            delivered_qty += q

    var out := {
        "version": int(_state["version"]),
        "day": day,
        "post_id": post_id,
        "owner": oid,
        "pid": pid,
        "port": post["port"],
        "destination": post["destination"],
        "days": days,
        "size": size,
        "open_qty": open_qty,
        "eligible_qty": eligible_qty,
        "reserved_qty": reserved_qty,
        "in_transit_qty": in_transit_qty,
        "delivered_qty": delivered_qty,
        "owner_available_cash": float(_state["owners"][oid]),
    }

    if not carrier_id.is_empty():
        if not _state["carriers"].has(carrier_id):
            out["can_accept"] = false
            out["reason"] = "unknown_carrier"
            return _ok(out)
        var c: Dictionary = _state["carriers"][carrier_id]
        var active_trip_id := _find_active_trip(_state, carrier_id)
        var trip_load := 0
        var existing_qty := 0
        var existing_escrow := 0.0
        var use_trip := trip_id
        if use_trip.is_empty():
            use_trip = ""
        elif not _state["trips"].has(use_trip):
            out["can_accept"] = false
            out["reason"] = "unknown_trip"
            return _ok(out)
        else:
            var tr: Dictionary = _state["trips"][use_trip]
            if tr["carrier_id"] != carrier_id or tr["state"] != "loading" or tr["port"] != post["port"] or tr["destination"] != post["destination"]:
                out["can_accept"] = false
                out["reason"] = "trip_mismatch_or_closed"
                return _ok(out)
            trip_load = _calc_trip_load(_state, use_trip)
            for ctid in tr["contract_ids"]:
                var ct: Dictionary = _state["contracts"][ctid]
                if ct["post_id"] == post_id and ct["state"] == "reserved":
                    existing_qty = int(ct["qty"])
                    existing_escrow = float(ct["escrow_amount"])
                    break
        var rem_cap := int(c["capacity"]) - int(c["external_load"]) - trip_load
        out["carrier_remaining_capacity"] = rem_cap
        out["already_escrowed"] = existing_escrow
        if req_qty <= 0:
            out["can_accept"] = false
            out["reason"] = "invalid_qty"
            return _ok(out)
        var req_load := _safe_mul_load(req_qty, size)
        if req_load <= 0:
            out["can_accept"] = false
            out["reason"] = "load_overflow"
            return _ok(out)
        var total_reward := calc_reward(existing_qty + req_qty, size, days)
        if not is_finite(total_reward):
            out["can_accept"] = false
            out["reason"] = "reward_overflow"
            return _ok(out)
        var delta_reward := total_reward - existing_escrow
        out["req_qty"] = req_qty
        out["req_load"] = req_load
        out["total_reward"] = total_reward
        out["delta_reward"] = delta_reward
        if not active_trip_id.is_empty() and active_trip_id != use_trip:
            out["can_accept"] = false
            out["reason"] = "carrier_busy"
        elif req_qty > eligible_qty:
            out["can_accept"] = false
            out["reason"] = "insufficient_eligible_qty"
        elif req_load > rem_cap:
            out["can_accept"] = false
            out["reason"] = "over_capacity"
        elif float(_state["owners"][oid]) + 1e-12 < delta_reward:
            out["can_accept"] = false
            out["reason"] = "insufficient_owner_cash"
        else:
            out["can_accept"] = true
            out["reason"] = "ok"
    return _ok(out)


func _find_active_trip(st: Dictionary, carrier_id: String) -> String:
    for tid in st["trips"].keys():
        var tr: Dictionary = st["trips"][tid]
        if String(tr["carrier_id"]) == carrier_id and String(tr["state"]) != "closed":
            return String(tid)
    return ""


func _calc_trip_load(st: Dictionary, trip_id: String) -> int:
    var load_units := 0
    var tr: Dictionary = st["trips"][trip_id]
    for ctid in tr["contract_ids"]:
        var ct: Dictionary = st["contracts"][ctid]
        for iid in ct["item_ids"]:
            var it: Dictionary = st["items"][iid]
            var lot: Dictionary = st["lots"][it["lot_id"]]
            var sz: int = int(_initial_config["products"][lot["pid"]]["size"])
            var l := _safe_mul_load(int(it["qty"]), sz)
            if l < 0:
                return -1
            load_units += l
    return load_units


func get_state_view() -> Dictionary:
    if not _configured:
        return _err("not_initialized")
    var out := _state.duplicate(true)
    out["schema"] = SCHEMA
    out["schema_version"] = SCHEMA_VERSION
    out["initial_hash"] = _initial_hash
    out["escrow_total"] = get_escrow_total()
    return _ok(out)


func get_history() -> Array:
    if not _configured:
        return []
    return (_state["history"] as Array).duplicate(true)


func verify_ledger() -> Dictionary:
    if not _configured:
        return _err("not_initialized")
    return _verify_state(_state, _initial_config)


static func _is_strict_bool(v: Variant) -> bool:
    return typeof(v) == TYPE_BOOL


static func _has_str_field(d: Dictionary, k: String) -> bool:
    return d.has(k) and typeof(d[k]) == TYPE_STRING


static func _has_nonempty_str(d: Dictionary, k: String) -> bool:
    return d.has(k) and _is_nonempty_str(d[k])


static func _extract_id_num(id_str: String, prefix: String) -> int:
    var p := prefix + "-"
    if not id_str.begins_with(p):
        return -1
    var tail := id_str.substr(p.length())
    if tail.is_empty() or not tail.is_valid_int():
        return -1
    return int(tail)


func _verify_state(st: Dictionary, norm: Dictionary) -> Dictionary:
    for req_k in ["version", "day", "owners", "carriers", "lots", "items", "posts", "post_keys", "trips", "contracts", "op_log", "history", "counters"]:
        if not st.has(req_k):
            return _err("missing_state_key", req_k)
    for dict_k in ["owners", "carriers", "lots", "items", "posts", "post_keys", "trips", "contracts", "op_log", "counters"]:
        if typeof(st[dict_k]) != TYPE_DICTIONARY:
            return _err("bad_state_dict_type", dict_k)
    if typeof(st["history"]) != TYPE_ARRAY:
        return _err("bad_history")

    if not _is_strict_int(st["version"]) or int(st["version"]) < 0:
        return _err("bad_version")
    var cur_ver: int = int(st["version"])
    if not _is_strict_int(st["day"]) or int(st["day"]) < int(norm["day"]) or int(st["day"]) > MAX_DAY:
        return _err("date_reversal_state_day")
    var cur_day: int = int(st["day"])

    var ctrs: Dictionary = st["counters"]
    for ck in ["next_item_id", "next_post_id", "next_contract_id", "next_trip_id", "next_seq", "next_event_id"]:
        if not ctrs.has(ck) or not _is_strict_int(ctrs[ck]) or int(ctrs[ck]) < 1:
            return _err("bad_counter", ck)
    if not ctrs.has("next_branch") or typeof(ctrs["next_branch"]) != TYPE_DICTIONARY:
        return _err("bad_next_branch")
    if int(ctrs["next_event_id"]) != cur_ver + 1:
        return _err("event_counter_version_mismatch")

    var owners_d: Dictionary = st["owners"]
    var carriers_d: Dictionary = st["carriers"]
    var lots_d: Dictionary = st["lots"]
    var items_d: Dictionary = st["items"]
    var posts_d: Dictionary = st["posts"]
    var post_keys_d: Dictionary = st["post_keys"]
    var trips_d: Dictionary = st["trips"]
    var contracts_d: Dictionary = st["contracts"]
    var op_log_d: Dictionary = st["op_log"]
    var history_a: Array = st["history"]
    var next_branch_d: Dictionary = ctrs["next_branch"]

    var init_cash := 0.0
    var owner_init := {}
    for oid in norm["owners"].keys():
        var v := float(norm["owners"][oid])
        owner_init[oid] = v
        init_cash += v
        if not owners_d.has(oid) or not _is_finite_nonneg(owners_d[oid]):
            return _err("bad_owner_cash", oid)
    if owners_d.size() != norm["owners"].size():
        return _err("owner_set_mismatch")

    var carrier_init := {}
    for cid in norm["carriers"].keys():
        var cd: Dictionary = norm["carriers"][cid]
        carrier_init[cid] = float(cd["cash"])
        init_cash += float(cd["cash"])
        if not carriers_d.has(cid):
            return _err("missing_carrier", cid)
        var raw_sc: Variant = carriers_d[cid]
        if typeof(raw_sc) != TYPE_DICTIONARY:
            return _err("bad_carrier_entry", cid)
        var sc: Dictionary = raw_sc
        if not sc.has("cash") or not _is_finite_nonneg(sc["cash"]):
            return _err("bad_carrier_cash", cid)
        if not sc.has("capacity") or not _is_strict_int(sc["capacity"]) or int(sc["capacity"]) != int(cd["capacity"]):
            return _err("carrier_capacity_tampered", cid)
        if not sc.has("external_load") or not _is_strict_int(sc["external_load"]) or int(sc["external_load"]) != int(cd["external_load"]):
            return _err("carrier_ext_load_tampered", cid)
    if carriers_d.size() != norm["carriers"].size():
        return _err("carrier_set_mismatch")

    # Verify immutable parent lots match external initial definition
    var norm_lots_map := {}
    for nl in norm["lots"]:
        norm_lots_map[String(nl["lot_id"])] = nl
    if lots_d.size() != norm_lots_map.size():
        return _err("lot_set_mismatch")
    var lot_qty_sum := {}
    var lot_cost_sum := {}
    var lot_freight_sum := {}
    var lot_freight_delivered := {}
    var branch_seen := {}
    for lid in norm_lots_map.keys():
        if not lots_d.has(lid):
            return _err("missing_lot", lid)
        var raw_sl: Variant = lots_d[lid]
        if typeof(raw_sl) != TYPE_DICTIONARY:
            return _err("bad_lot_entry", lid)
        var nl: Dictionary = norm_lots_map[lid]
        var sl: Dictionary = raw_sl
        for str_fk in ["lot_id", "owner", "pid", "initial_location", "origin", "port", "destination"]:
            if not _has_nonempty_str(sl, str_fk):
                return _err("bad_lot_field_type", str_fk)
        if String(sl["lot_id"]) != lid or String(sl["owner"]) != String(nl["owner"]) \
                or String(sl["pid"]) != String(nl["pid"]) \
                or not sl.has("initial_qty") or not _is_strict_int(sl["initial_qty"]) or int(sl["initial_qty"]) != int(nl["qty"]) \
                or not sl.has("initial_cost_total") or not _is_finite_nonneg(sl["initial_cost_total"]) or abs(float(sl["initial_cost_total"]) - float(nl["cost_total"])) > EPS \
                or not sl.has("initial_paid_freight") or not _is_finite_nonneg(sl["initial_paid_freight"]) or abs(float(sl["initial_paid_freight"]) - float(nl["paid_freight"])) > EPS \
                or String(sl["initial_location"]) != String(nl["location"]) \
                or String(sl["origin"]) != String(nl["origin"]) \
                or String(sl["port"]) != String(nl["port"]) \
                or String(sl["destination"]) != String(nl["destination"]) \
                or not sl.has("available_day") or not _is_strict_int(sl["available_day"]) or int(sl["available_day"]) != int(nl["available_day"]):
            return _err("lot_definition_tampered", lid)
        if not next_branch_d.has(lid) or not _is_strict_int(next_branch_d[lid]) or int(next_branch_d[lid]) < 2:
            return _err("bad_branch_counter", lid)
        lot_qty_sum[lid] = 0
        lot_cost_sum[lid] = 0.0
        lot_freight_sum[lid] = 0.0
        lot_freight_delivered[lid] = 0.0
        branch_seen[lid] = {}

    # R2-2: Verify op_log structure and exact 1:1 correspondence with version & history
    for op_k in op_log_d.keys():
        if typeof(op_k) != TYPE_STRING or not _is_nonempty_str(op_k):
            return _err("bad_op_log_key")
        var op_entry: Variant = op_log_d[op_k]
        if typeof(op_entry) != TYPE_DICTIONARY:
            return _err("bad_op_log_entry", String(op_k))
        var oed: Dictionary = op_entry
        if not _has_nonempty_str(oed, "payload_hash") or not oed.has("result") or typeof(oed["result"]) != TYPE_DICTIONARY:
            return _err("bad_op_log_fields", String(op_k))

    if history_a.size() != cur_ver:
        return _err("history_version_count_mismatch")
    if op_log_d.size() != history_a.size():
        return _err("op_log_history_count_mismatch")

    var prev_hday := int(norm["day"])
    var seen_ev_ids := {}
    var seen_op_ids := {}
    var deposit_avail_by_seq := {}
    var accept_day_by_item := {}
    var valid_ev_types := ["deposit", "accept", "depart", "deliver"]
    for idx in range(history_a.size()):
        var raw_ev: Variant = history_a[idx]
        if typeof(raw_ev) != TYPE_DICTIONARY:
            return _err("bad_history_entry")
        var ev: Dictionary = raw_ev
        for ev_sk in ["event_id", "op_id", "type"]:
            if not _has_nonempty_str(ev, ev_sk):
                return _err("bad_history_field_type", ev_sk)
        var ev_id_str: String = String(ev["event_id"])
        var exp_ev_id := _fmt_id("EV", idx + 1)
        if ev_id_str != exp_ev_id or seen_ev_ids.has(ev_id_str):
            return _err("bad_event_id_sequence", ev_id_str)
        seen_ev_ids[ev_id_str] = true
        if not ev.has("version") or not _is_strict_int(ev["version"]) or int(ev["version"]) != idx + 1:
            return _err("history_version_mismatch", ev_id_str)
        if not ev.has("day") or not _is_strict_int(ev["day"]) or int(ev["day"]) < prev_hday or int(ev["day"]) > cur_day:
            return _err("history_date_reversal", ev_id_str)
        var ev_day: int = int(ev["day"])
        prev_hday = ev_day
        var ev_type: String = String(ev["type"])
        if not valid_ev_types.has(ev_type):
            return _err("invalid_history_event_type", ev_type)
        if not ev.has("data") or typeof(ev["data"]) != TYPE_DICTIONARY:
            return _err("bad_history_data", ev_id_str)
        var ev_data: Dictionary = ev["data"]
        var h_op: String = String(ev["op_id"])
        if seen_op_ids.has(h_op):
            return _err("duplicate_history_op_id", h_op)
        seen_op_ids[h_op] = true
        if not op_log_d.has(h_op):
            return _err("orphan_history_op", h_op)
        var res: Dictionary = op_log_d[h_op]["result"]
        if not res.has("ok") or not _is_strict_bool(res["ok"]) or not bool(res["ok"]):
            return _err("op_log_result_not_ok", h_op)
        if not res.has("replayed") or not _is_strict_bool(res["replayed"]) or bool(res["replayed"]):
            return _err("op_log_result_replayed_flag", h_op)
        if not _has_nonempty_str(res, "event_id") or String(res["event_id"]) != ev_id_str:
            return _err("op_log_result_event_id_mismatch", h_op)
        if not res.has("version") or not _is_strict_int(res["version"]) or int(res["version"]) != idx + 1:
            return _err("op_log_result_version_mismatch", h_op)

        if ev_type == "deposit":
            for dk in ["lot_id", "post_id"]:
                if not _has_nonempty_str(ev_data, dk) or not _has_nonempty_str(res, dk) or String(res[dk]) != String(ev_data[dk]):
                    return _err("deposit_history_result_mismatch", dk)
            for di in ["seq", "available_day", "qty"]:
                if not ev_data.has(di) or not _is_strict_int(ev_data[di]) or not res.has(di) or not _is_strict_int(res[di]) or int(res[di]) != int(ev_data[di]):
                    return _err("deposit_history_int_mismatch", di)
            var d_lid: String = String(ev_data["lot_id"])
            if not lots_d.has(d_lid):
                return _err("deposit_history_unknown_lot", d_lid)
            var d_seq: int = int(ev_data["seq"])
            var d_avail: int = int(ev_data["available_day"])
            var d_qty: int = int(ev_data["qty"])
            if d_seq <= 0 or d_seq >= int(ctrs["next_seq"]) or deposit_avail_by_seq.has(d_seq):
                return _err("deposit_history_bad_seq", str(d_seq))
            var d_lot_avail: int = int((lots_d[d_lid] as Dictionary)["available_day"])
            if d_avail < d_lot_avail or d_avail > MAX_DAY or d_qty <= 0:
                return _err("deposit_history_bad_available_day", d_lid)
            deposit_avail_by_seq[d_seq] = {"lot_id": d_lid, "available_day": d_avail, "post_id": String(ev_data["post_id"])}
        elif ev_type == "accept":
            for ak in ["trip_id", "contract_id", "post_id", "carrier_id"]:
                if not _has_nonempty_str(ev_data, ak):
                    return _err("accept_history_bad_field", ak)
            for rk in ["trip_id", "contract_id"]:
                if not _has_nonempty_str(res, rk) or String(res[rk]) != String(ev_data[rk]):
                    return _err("accept_history_result_mismatch", rk)
            if not ev_data.has("qty") or not _is_strict_int(ev_data["qty"]) or not res.has("qty") or not _is_strict_int(res["qty"]) or int(res["qty"]) != int(ev_data["qty"]):
                return _err("accept_history_qty_mismatch", ev_id_str)
            if not ev_data.has("item_ids") or typeof(ev_data["item_ids"]) != TYPE_ARRAY:
                return _err("accept_history_bad_items", ev_id_str)
            for raw_aiid in ev_data["item_ids"]:
                if typeof(raw_aiid) != TYPE_STRING or not _is_nonempty_str(raw_aiid):
                    return _err("accept_history_bad_item_id", ev_id_str)
                var aiid: String = String(raw_aiid)
                if accept_day_by_item.has(aiid):
                    return _err("accept_history_dup_item_id", aiid)
                accept_day_by_item[aiid] = ev_day
        elif ev_type == "depart":
            if not _has_nonempty_str(ev_data, "trip_id") or not _has_nonempty_str(res, "trip_id") or String(res["trip_id"]) != String(ev_data["trip_id"]):
                return _err("depart_history_trip_mismatch", ev_id_str)
            for di in ["depart_day", "eta"]:
                if not ev_data.has(di) or not _is_strict_int(ev_data[di]) or not res.has(di) or not _is_strict_int(res[di]) or int(res[di]) != int(ev_data[di]):
                    return _err("depart_history_day_mismatch", di)
        elif ev_type == "deliver":
            for lk in ["contract_id", "trip_id", "destination"]:
                if not _has_nonempty_str(ev_data, lk) or not _has_nonempty_str(res, lk) or String(res[lk]) != String(ev_data[lk]):
                    return _err("deliver_history_result_mismatch", lk)
            if not ev_data.has("qty") or not _is_strict_int(ev_data["qty"]) or not res.has("qty") or not _is_strict_int(res["qty"]) or int(res["qty"]) != int(ev_data["qty"]):
                return _err("deliver_history_qty_mismatch", ev_id_str)

    # Verify posts and post_keys consistency
    var post_key_check := {}
    for raw_pid_key in posts_d.keys():
        if typeof(raw_pid_key) != TYPE_STRING:
            return _err("bad_post_key_type")
        var p_id: String = String(raw_pid_key)
        var pnum := _extract_id_num(p_id, "POST")
        if pnum <= 0 or pnum >= int(ctrs["next_post_id"]):
            return _err("bad_post_id_counter", p_id)
        var raw_post: Variant = posts_d[p_id]
        if typeof(raw_post) != TYPE_DICTIONARY:
            return _err("bad_post_entry", p_id)
        var post: Dictionary = raw_post
        for psk in ["post_id", "owner", "pid", "port", "destination", "group_key"]:
            if not _has_nonempty_str(post, psk):
                return _err("bad_post_field_type", psk)
        if String(post["post_id"]) != p_id:
            return _err("post_id_mismatch", p_id)
        var p_owner: String = String(post["owner"])
        var p_pid: String = String(post["pid"])
        var p_port: String = String(post["port"])
        var p_dst: String = String(post["destination"])
        if not owners_d.has(p_owner) or not norm["products"].has(p_pid):
            return _err("bad_post_refs", p_id)
        var rkey := "%s->%s" % [p_port, p_dst]
        if not norm["routes"].has(rkey) or not post.has("days") or not _is_strict_int(post["days"]) or int(post["days"]) != int(norm["routes"][rkey]):
            return _err("bad_post_route", p_id)
        var gkey := _post_group_key(p_owner, p_pid, p_port, p_dst, int(post["days"]))
        if String(post["group_key"]) != gkey:
            return _err("bad_post_group_key", p_id)
        if post_key_check.has(gkey) or not post_keys_d.has(gkey) or typeof(post_keys_d[gkey]) != TYPE_STRING or String(post_keys_d[gkey]) != p_id:
            return _err("post_key_mismatch", p_id)
        post_key_check[gkey] = p_id
    if post_key_check.size() != post_keys_d.size():
        return _err("orphan_post_key")

    # Verify trips and active-trip uniqueness per carrier
    var active_trip_by_carrier := {}
    var seen_contract_in_trips := {}
    for raw_tid_key in trips_d.keys():
        if typeof(raw_tid_key) != TYPE_STRING:
            return _err("bad_trip_key_type")
        var tid: String = String(raw_tid_key)
        var tnum := _extract_id_num(tid, "TR")
        if tnum <= 0 or tnum >= int(ctrs["next_trip_id"]):
            return _err("bad_trip_id_counter", tid)
        var raw_tr: Variant = trips_d[tid]
        if typeof(raw_tr) != TYPE_DICTIONARY:
            return _err("bad_trip_entry", tid)
        var tr: Dictionary = raw_tr
        for tsk in ["trip_id", "carrier_id", "port", "destination", "state"]:
            if not _has_nonempty_str(tr, tsk):
                return _err("bad_trip_field_type", tsk)
        if String(tr["trip_id"]) != tid:
            return _err("trip_id_mismatch", tid)
        var cid: String = String(tr["carrier_id"])
        if not carriers_d.has(cid):
            return _err("orphan_trip_carrier", tid)
        var rkey := "%s->%s" % [String(tr["port"]), String(tr["destination"])]
        if not norm["routes"].has(rkey) or not tr.has("days") or not _is_strict_int(tr["days"]) or int(tr["days"]) != int(norm["routes"][rkey]):
            return _err("bad_trip_route", tid)
        var tstate: String = String(tr["state"])
        if not TRIP_STATES.has(tstate):
            return _err("invalid_trip_state", tid)
        if tstate != "closed":
            if active_trip_by_carrier.has(cid):
                return _err("duplicate_active_trip_for_carrier", cid)
            active_trip_by_carrier[cid] = tid
        if not tr.has("depart_day") or not _is_strict_int(tr["depart_day"]) \
                or not tr.has("eta") or not _is_strict_int(tr["eta"]) \
                or not tr.has("closed_day") or not _is_strict_int(tr["closed_day"]):
            return _err("bad_trip_day_fields", tid)
        if tstate == "loading":
            if int(tr["depart_day"]) != -1 or int(tr["eta"]) != -1 or int(tr["closed_day"]) != -1:
                return _err("bad_loading_trip_days", tid)
        else:
            if int(tr["depart_day"]) < int(norm["day"]) or int(tr["depart_day"]) > cur_day:
                return _err("trip_depart_date_invalid", tid)
            if int(tr["eta"]) != int(tr["depart_day"]) + int(tr["days"]):
                return _err("trip_eta_mismatch", tid)
            if tstate == "closed":
                if int(tr["closed_day"]) < int(tr["eta"]) or int(tr["closed_day"]) > cur_day:
                    return _err("trip_closed_date_invalid", tid)
            elif int(tr["closed_day"]) != -1:
                return _err("in_transit_trip_has_closed_day", tid)
        if not tr.has("contract_ids") or typeof(tr["contract_ids"]) != TYPE_ARRAY:
            return _err("bad_trip_contracts", tid)
        var tr_ct_ids: Array = tr["contract_ids"]
        if tstate != "loading" and tr_ct_ids.is_empty():
            return _err("empty_departed_trip", tid)
        for raw_ctid in tr_ct_ids:
            if typeof(raw_ctid) != TYPE_STRING or not _is_nonempty_str(raw_ctid):
                return _err("bad_trip_contract_id_type", tid)
            var ctid: String = String(raw_ctid)
            if not contracts_d.has(ctid) or seen_contract_in_trips.has(ctid):
                return _err("bad_or_dup_trip_contract", ctid)
            seen_contract_in_trips[ctid] = tid

    # Verify contracts, no double-reservation, rewards/escrow/paid, owner/carrier balance accounting
    var owner_spent := {}
    for oid in owners_d.keys():
        owner_spent[oid] = 0.0
    var carrier_earned := {}
    for cid in carriers_d.keys():
        carrier_earned[cid] = 0.0
    var escrow_sum := 0.0
    var item_to_contract := {}
    var trip_active_load := {}
    var trip_all_delivered := {}
    for tid in trips_d.keys():
        trip_active_load[tid] = 0
        trip_all_delivered[tid] = true

    for raw_ctid_key in contracts_d.keys():
        if typeof(raw_ctid_key) != TYPE_STRING:
            return _err("bad_contract_key_type")
        var ctid: String = String(raw_ctid_key)
        var cnum := _extract_id_num(ctid, "CT")
        if cnum <= 0 or cnum >= int(ctrs["next_contract_id"]):
            return _err("bad_contract_id_counter", ctid)
        var raw_ct: Variant = contracts_d[ctid]
        if typeof(raw_ct) != TYPE_DICTIONARY:
            return _err("bad_contract_entry", ctid)
        var ct: Dictionary = raw_ct
        for csk in ["contract_id", "trip_id", "post_id", "owner", "carrier_id", "pid", "port", "destination", "state"]:
            if not _has_nonempty_str(ct, csk):
                return _err("bad_contract_field_type", csk)
        if String(ct["contract_id"]) != ctid:
            return _err("contract_id_mismatch", ctid)
        var tid: String = String(ct["trip_id"])
        var p_id: String = String(ct["post_id"])
        if not trips_d.has(tid) or not posts_d.has(p_id):
            return _err("orphan_contract_ref", ctid)
        if String(seen_contract_in_trips.get(ctid, "")) != tid:
            return _err("contract_trip_link_mismatch", ctid)
        var tr: Dictionary = trips_d[tid]
        var post: Dictionary = posts_d[p_id]
        var cstate: String = String(ct["state"])
        if not CONTRACT_STATES.has(cstate):
            return _err("invalid_contract_state", ctid)
        if not ct.has("days") or not _is_strict_int(ct["days"]):
            return _err("bad_contract_days", ctid)
        if String(ct["owner"]) != String(post["owner"]) or String(ct["pid"]) != String(post["pid"]) \
                or String(ct["port"]) != String(post["port"]) or String(ct["destination"]) != String(post["destination"]) \
                or int(ct["days"]) != int(post["days"]) or String(ct["carrier_id"]) != String(tr["carrier_id"]) \
                or String(ct["port"]) != String(tr["port"]) or String(ct["destination"]) != String(tr["destination"]):
            return _err("contract_metadata_mismatch", ctid)
        var sz: int = int(norm["products"][ct["pid"]]["size"])
        if not ct.has("size") or not _is_strict_int(ct["size"]) or int(ct["size"]) != sz:
            return _err("contract_size_tampered", ctid)
        if not ct.has("qty") or not _is_strict_int(ct["qty"]) or int(ct["qty"]) <= 0:
            return _err("invalid_contract_qty", ctid)
        var expected_reward := calc_reward(int(ct["qty"]), sz, int(ct["days"]))
        if not is_finite(expected_reward) or not ct.has("total_reward") or not _is_finite_nonneg(ct["total_reward"]) or abs(float(ct["total_reward"]) - expected_reward) > EPS:
            return _err("contract_reward_tampered", ctid)
        if not ct.has("escrow_amount") or not _is_finite_nonneg(ct["escrow_amount"]) \
                or not ct.has("paid_amount") or not _is_finite_nonneg(ct["paid_amount"]):
            return _err("contract_amounts_invalid", ctid)
        if not ct.has("depart_day") or not _is_strict_int(ct["depart_day"]) \
                or not ct.has("eta") or not _is_strict_int(ct["eta"]) \
                or not ct.has("delivered_day") or not _is_strict_int(ct["delivered_day"]):
            return _err("contract_day_fields_invalid", ctid)
        if cstate == "reserved":
            if String(tr["state"]) != "loading" or abs(float(ct["escrow_amount"]) - expected_reward) > EPS or float(ct["paid_amount"]) > EPS:
                return _err("reserved_contract_mismatch", ctid)
            if int(ct["depart_day"]) != -1 or int(ct["eta"]) != -1 or int(ct["delivered_day"]) != -1:
                return _err("reserved_contract_days_invalid", ctid)
            trip_all_delivered[tid] = false
        elif cstate == "in_transit":
            if String(tr["state"]) != "in_transit" or abs(float(ct["escrow_amount"]) - expected_reward) > EPS or float(ct["paid_amount"]) > EPS:
                return _err("in_transit_contract_mismatch", ctid)
            if int(ct["depart_day"]) != int(tr["depart_day"]) or int(ct["eta"]) != int(tr["eta"]) or int(ct["delivered_day"]) != -1:
                return _err("contract_transit_days_mismatch", ctid)
            trip_all_delivered[tid] = false
        elif cstate == "delivered":
            if float(ct["escrow_amount"]) > EPS or abs(float(ct["paid_amount"]) - expected_reward) > EPS:
                return _err("delivered_contract_mismatch", ctid)
            if int(ct["depart_day"]) != int(tr["depart_day"]) or int(ct["eta"]) != int(tr["eta"]):
                return _err("contract_transit_days_mismatch", ctid)
            if int(ct["delivered_day"]) < int(ct["eta"]) or int(ct["delivered_day"]) > cur_day:
                return _err("contract_delivered_day_invalid", ctid)
            var lf_sum := 0.0
            if not ct.has("lot_freight") or typeof(ct["lot_freight"]) != TYPE_DICTIONARY:
                return _err("missing_contract_lot_freight", ctid)
            for lfk in (ct["lot_freight"] as Dictionary).keys():
                if typeof(lfk) != TYPE_STRING or not lot_freight_delivered.has(String(lfk)) or not _is_finite_nonneg(ct["lot_freight"][lfk]):
                    return _err("bad_contract_lot_freight", ctid)
                var fv := float(ct["lot_freight"][lfk])
                lot_freight_delivered[String(lfk)] = float(lot_freight_delivered[String(lfk)]) + fv
                lf_sum += fv
            if abs(lf_sum - expected_reward) > EPS:
                return _err("contract_lot_freight_sum_mismatch", ctid)

        if not ct.has("item_ids") or typeof(ct["item_ids"]) != TYPE_ARRAY or (ct["item_ids"] as Array).is_empty():
            return _err("bad_contract_items", ctid)
        var ct_qsum := 0
        for raw_iid in ct["item_ids"]:
            if typeof(raw_iid) != TYPE_STRING or not _is_nonempty_str(raw_iid):
                return _err("bad_contract_item_id_type", ctid)
            var iid: String = String(raw_iid)
            if not items_d.has(iid):
                return _err("orphan_contract_item", iid)
            var raw_it_ref: Variant = items_d[iid]
            if typeof(raw_it_ref) != TYPE_DICTIONARY:
                return _err("bad_item_entry", iid)
            if item_to_contract.has(iid):
                return _err("double_reserved_item", iid)
            item_to_contract[iid] = ctid
            var it: Dictionary = raw_it_ref
            if not _has_nonempty_str(it, "lot_id") or not _has_str_field(it, "post_id") \
                    or not it.has("qty") or not _is_strict_int(it["qty"]) or int(it["qty"]) <= 0:
                return _err("bad_contract_item_fields", iid)
            var it_lid: String = String(it["lot_id"])
            if not lots_d.has(it_lid):
                return _err("orphan_item_lot", iid)
            var lot: Dictionary = lots_d[it_lid]
            if String(lot["owner"]) != String(ct["owner"]) or String(lot["pid"]) != String(ct["pid"]) \
                    or String(it["post_id"]) != p_id:
                return _err("contract_item_owner_mismatch", iid)
            ct_qsum += int(it["qty"])
            if cstate == "reserved" or cstate == "in_transit":
                var l := _safe_mul_load(int(it["qty"]), sz)
                if l < 0:
                    return _err("load_overflow", iid)
                trip_active_load[tid] = int(trip_active_load[tid]) + l
        if ct_qsum != int(ct["qty"]):
            return _err("contract_qty_mismatch", ctid)

        owner_spent[ct["owner"]] = float(owner_spent[ct["owner"]]) + float(ct["escrow_amount"]) + float(ct["paid_amount"])
        carrier_earned[ct["carrier_id"]] = float(carrier_earned[ct["carrier_id"]]) + float(ct["paid_amount"])
        escrow_sum += float(ct["escrow_amount"])

    if seen_contract_in_trips.size() != contracts_d.size():
        return _err("orphan_trip_contract")
    for tid in trips_d.keys():
        var tr: Dictionary = trips_d[tid]
        var cid: String = String(tr["carrier_id"])
        var cap: int = int(carriers_d[cid]["capacity"])
        var ext_load: int = int(carriers_d[cid]["external_load"])
        if String(tr["state"]) != "closed":
            if ext_load + int(trip_active_load[tid]) > cap:
                return _err("trip_over_capacity", String(tid))
        elif not bool(trip_all_delivered[tid]):
            return _err("closed_trip_has_undelivered", String(tid))

    # Verify living items, available_day consistency (R2-1), branch uniqueness, counter bounds, and lot conservation
    for raw_iid_key in items_d.keys():
        if typeof(raw_iid_key) != TYPE_STRING:
            return _err("bad_item_key_type")
        var iid: String = String(raw_iid_key)
        var inum := _extract_id_num(iid, "IT")
        if inum <= 0 or inum >= int(ctrs["next_item_id"]):
            return _err("bad_item_id_counter", iid)
        var raw_it: Variant = items_d[iid]
        if typeof(raw_it) != TYPE_DICTIONARY:
            return _err("bad_item_entry", iid)
        var it: Dictionary = raw_it
        for isk in ["item_id", "lot_id", "state", "location"]:
            if not _has_nonempty_str(it, isk):
                return _err("bad_item_field_type", isk)
        for osk in ["carrier_id", "post_id", "contract_id", "trip_id"]:
            if not _has_str_field(it, osk):
                return _err("bad_item_ref_field_type", osk)
        if String(it["item_id"]) != iid:
            return _err("item_id_key_mismatch", iid)
        var lid: String = String(it["lot_id"])
        if not lots_d.has(lid):
            return _err("orphan_item_lot", iid)
        if not it.has("branch_id") or not _is_strict_int(it["branch_id"]) or int(it["branch_id"]) <= 0 or int(it["branch_id"]) >= int(next_branch_d[lid]):
            return _err("bad_branch_id_counter", iid)
        var br_key: int = int(it["branch_id"])
        if branch_seen[lid].has(br_key):
            return _err("duplicate_branch_id", iid)
        branch_seen[lid][br_key] = true
        var sname: String = String(it["state"])
        if not ITEM_STATES.has(sname):
            return _err("invalid_item_state", iid)
        if not it.has("qty") or not _is_strict_int(it["qty"]) or int(it["qty"]) <= 0:
            return _err("invalid_item_qty", iid)
        if not it.has("cost_total") or not _is_finite_nonneg(it["cost_total"]) \
                or not it.has("paid_freight") or not _is_finite_nonneg(it["paid_freight"]):
            return _err("invalid_item_amount", iid)
        if not it.has("seq") or not _is_strict_int(it["seq"]) or int(it["seq"]) < 0 or int(it["seq"]) >= int(ctrs["next_seq"]):
            return _err("bad_seq_counter", iid)
        # R2-1: Validate item available_day presence, strict int type, range, lot floor, and deposit/accept history
        if not it.has("available_day") or not _is_strict_int(it["available_day"]):
            return _err("missing_or_bad_item_available_day", iid)
        var it_avail: int = int(it["available_day"])
        if it_avail < 0 or it_avail > MAX_DAY:
            return _err("item_available_day_out_of_range", iid)
        var lot: Dictionary = lots_d[lid]
        if it_avail < int(lot["available_day"]):
            return _err("item_available_day_before_lot", iid)

        var loc: String = String(it["location"])
        var it_seq: int = int(it["seq"])
        if sname == "owner_origin":
            if loc != String(lot["initial_location"]) or not String(it["post_id"]).is_empty() \
                    or not String(it["contract_id"]).is_empty() or not String(it["trip_id"]).is_empty() \
                    or item_to_contract.has(iid) or it_seq != 0 or it_avail != int(lot["available_day"]):
                return _err("bad_owner_origin_item", iid)
        else:
            if it_seq <= 0 or not deposit_avail_by_seq.has(it_seq):
                return _err("item_missing_deposit_history", iid)
            var dep_info: Dictionary = deposit_avail_by_seq[it_seq]
            if String(dep_info["lot_id"]) != lid or int(dep_info["available_day"]) != it_avail:
                return _err("item_available_day_deposit_mismatch", iid)
            if sname == "port_open":
                var it_post_id: String = String(it["post_id"])
                if loc != String(lot["port"]) or not posts_d.has(it_post_id) \
                        or not String(it["contract_id"]).is_empty() or not String(it["trip_id"]).is_empty() \
                        or item_to_contract.has(iid):
                    return _err("bad_port_open_item", iid)
                if it_post_id != String(dep_info["post_id"]):
                    return _err("item_post_deposit_mismatch", iid)
                var port_post: Dictionary = posts_d[it_post_id]
                var lot_rkey := "%s->%s" % [String(lot["port"]), String(lot["destination"])]
                if String(port_post["owner"]) != String(lot["owner"]) \
                        or String(port_post["pid"]) != String(lot["pid"]) \
                        or String(port_post["port"]) != String(lot["port"]) \
                        or String(port_post["destination"]) != String(lot["destination"]) \
                        or not norm["routes"].has(lot_rkey) \
                        or int(port_post["days"]) != int(norm["routes"][lot_rkey]):
                    return _err("port_open_post_lot_mismatch", iid)
            elif sname == "reserved":
                var ctid: String = String(it["contract_id"])
                if loc != String(lot["port"]) or not contracts_d.has(ctid) \
                        or String(item_to_contract.get(iid, "")) != ctid \
                        or String(contracts_d[ctid]["state"]) != "reserved" \
                        or String(it["trip_id"]) != String(contracts_d[ctid]["trip_id"]):
                    return _err("bad_reserved_item", iid)
                if not accept_day_by_item.has(iid) or it_avail > int(accept_day_by_item[iid]):
                    return _err("item_accepted_before_available_day", iid)
            elif sname == "in_transit":
                var ctid: String = String(it["contract_id"])
                if not contracts_d.has(ctid) or loc != String(it["carrier_id"]) or not carriers_d.has(loc) \
                        or String(item_to_contract.get(iid, "")) != ctid \
                        or String(contracts_d[ctid]["state"]) != "in_transit" \
                        or String(it["carrier_id"]) != String(contracts_d[ctid]["carrier_id"]) \
                        or String(it["trip_id"]) != String(contracts_d[ctid]["trip_id"]):
                    return _err("bad_in_transit_item", iid)
                if not accept_day_by_item.has(iid) or it_avail > int(accept_day_by_item[iid]) \
                        or it_avail > int(contracts_d[ctid]["depart_day"]):
                    return _err("item_in_transit_before_available_day", iid)
            elif sname == "delivered":
                if loc != String(lot["destination"]) or not String(it["carrier_id"]).is_empty() \
                        or not String(it["contract_id"]).is_empty() or not String(it["trip_id"]).is_empty():
                    return _err("bad_delivered_item", iid)
                if not item_to_contract.has(iid):
                    return _err("orphan_delivered_item", iid)
                var dct_id: String = String(item_to_contract[iid])
                if String(contracts_d[dct_id]["state"]) != "delivered":
                    return _err("delivered_item_contract_mismatch", iid)
                if not accept_day_by_item.has(iid) or it_avail > int(accept_day_by_item[iid]) \
                        or it_avail > int(contracts_d[dct_id]["depart_day"]):
                    return _err("item_delivered_before_available_day", iid)
        lot_qty_sum[lid] = int(lot_qty_sum[lid]) + int(it["qty"])
        lot_cost_sum[lid] = float(lot_cost_sum[lid]) + float(it["cost_total"])
        lot_freight_sum[lid] = float(lot_freight_sum[lid]) + float(it["paid_freight"])

    for lid in lots_d.keys():
        var lot: Dictionary = lots_d[lid]
        if int(lot_qty_sum[lid]) != int(lot["initial_qty"]):
            return _err("lot_qty_conservation", lid)
        if abs(float(lot_cost_sum[lid]) - float(lot["initial_cost_total"])) > EPS:
            return _err("lot_cost_conservation", lid)
        if abs((float(lot_freight_sum[lid]) - float(lot["initial_paid_freight"])) - float(lot_freight_delivered[lid])) > EPS:
            return _err("lot_freight_conservation", lid)

    var cur_cash := 0.0
    for oid in owners_d.keys():
        var oc: float = float(owners_d[oid])
        cur_cash += oc
        if abs(oc - (float(owner_init[oid]) - float(owner_spent[oid]))) > EPS:
            return _err("owner_cash_conservation", oid)
    for cid in carriers_d.keys():
        var cc: float = float(carriers_d[cid]["cash"])
        cur_cash += cc
        if abs(cc - (float(carrier_init[cid]) + float(carrier_earned[cid]))) > EPS:
            return _err("carrier_cash_conservation", cid)
    if abs((cur_cash + escrow_sum) - init_cash) > EPS:
        return _err("cash_conservation")

    return _ok()


func export_snapshot() -> Dictionary:
    if not _configured:
        return _err("not_initialized")
    var snap := {
        "schema": SCHEMA,
        "schema_version": SCHEMA_VERSION,
        "initial_hash": _initial_hash,
        "initial_config": _initial_config.duplicate(true),
        "state": _state.duplicate(true),
    }
    return _ok({"snapshot": snap})


func restore_snapshot(snapshot: Variant, external_initial_def: Variant) -> Dictionary:
    # Build and verify everything on isolated candidates; never mutate live state on failure.
    if typeof(snapshot) != TYPE_DICTIONARY:
        return _err("invalid_snapshot_type")
    var snap: Dictionary = snapshot
    for rk in ["schema", "schema_version", "initial_hash", "initial_config", "state"]:
        if not snap.has(rk):
            return _err("missing_snapshot_key", rk)
    if typeof(snap["schema"]) != TYPE_STRING or String(snap["schema"]) != SCHEMA:
        return _err("unsupported_schema")
    if not _is_strict_int(snap["schema_version"]) or int(snap["schema_version"]) != SCHEMA_VERSION:
        return _err("unsupported_schema_version")
    var ext_chk := _validate_and_normalize_config(external_initial_def)
    if not ext_chk["ok"]:
        return _err("invalid_external_initial_def", String(ext_chk.get("reason", "")))
    var ext_norm: Dictionary = ext_chk["config"]
    var ext_hash := _hash_dict(ext_norm)
    if typeof(snap["initial_hash"]) != TYPE_STRING or not _is_nonempty_str(snap["initial_hash"]) or String(snap["initial_hash"]) != ext_hash:
        return _err("initial_hash_mismatch")
    if typeof(snap["initial_config"]) != TYPE_DICTIONARY:
        return _err("invalid_snapshot_initial_config")
    var snap_cfg_hash := _hash_dict(snap["initial_config"])
    if snap_cfg_hash != ext_hash:
        return _err("initial_config_mismatch")
    if typeof(snap["state"]) != TYPE_DICTIONARY:
        return _err("invalid_snapshot_state_type")

    var cand_state: Dictionary = (snap["state"] as Dictionary).duplicate(true)
    var inv := _verify_state(cand_state, ext_norm)
    if not inv["ok"]:
        return inv

    # Replace atomically after all checks succeed.
    _initial_config = ext_norm.duplicate(true)
    _initial_hash = ext_hash
    _state = cand_state
    _configured = true
    return _ok({"version": int(_state["version"]), "day": int(_state["day"]), "initial_hash": _initial_hash})

