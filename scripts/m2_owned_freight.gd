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


func _verify_state(st: Dictionary, norm: Dictionary) -> Dictionary:
    var loc_set := {}
    for l in norm["locations"]:
        loc_set[l] = true

    var init_cash := 0.0
    var owner_init := {}
    for oid in norm["owners"].keys():
        var v := float(norm["owners"][oid])
        owner_init[oid] = v
        init_cash += v
        if not st["owners"].has(oid) or not _is_finite_nonneg(st["owners"][oid]):
            return _err("bad_owner_cash", oid)
    if st["owners"].size() != norm["owners"].size():
        return _err("owner_set_mismatch")

    var carrier_init := {}
    for cid in norm["carriers"].keys():
        var cd: Dictionary = norm["carriers"][cid]
        carrier_init[cid] = float(cd["cash"])
        init_cash += float(cd["cash"])
        if not st["carriers"].has(cid):
            return _err("missing_carrier", cid)
        var sc: Dictionary = st["carriers"][cid]
        if not _is_finite_nonneg(sc["cash"]):
            return _err("bad_carrier_cash", cid)
        if not _is_strict_int(sc["capacity"]) or int(sc["capacity"]) != int(cd["capacity"]):
            return _err("carrier_capacity_tampered", cid)
        if not _is_strict_int(sc["external_load"]) or int(sc["external_load"]) != int(cd["external_load"]):
            return _err("carrier_ext_load_tampered", cid)
    if st["carriers"].size() != norm["carriers"].size():
        return _err("carrier_set_mismatch")

    var lot_qty_sum := {}
    var lot_cost_sum := {}
    var lot_freight_sum := {}
    for lid in st["lots"].keys():
        lot_qty_sum[lid] = 0
        lot_cost_sum[lid] = 0.0
        lot_freight_sum[lid] = 0.0

    for iid in st["items"].keys():
        var it: Dictionary = st["items"][iid]
        if String(it["item_id"]) != String(iid):
            return _err("item_id_key_mismatch", String(iid))
        var lid: String = it["lot_id"]
        if not st["lots"].has(lid):
            return _err("orphan_item_lot", String(iid))
        if not ITEM_STATES.has(String(it["state"])):
            return _err("invalid_item_state", String(iid))
        if not _is_strict_int(it["qty"]) or int(it["qty"]) <= 0:
            return _err("invalid_item_qty", String(iid))
        if not _is_finite_nonneg(it["cost_total"]) or not _is_finite_nonneg(it["paid_freight"]):
            return _err("invalid_item_amount", String(iid))
        var lot: Dictionary = st["lots"][lid]
        var sname: String = it["state"]
        var loc: String = it["location"]
        if sname == "owner_origin":
            if loc != String(lot["initial_location"]):
                return _err("bad_owner_origin_loc", String(iid))
        elif sname == "port_open":
            if loc != String(lot["port"]) or not st["posts"].has(it["post_id"]):
                return _err("bad_port_open_item", String(iid))
        elif sname == "reserved":
            if loc != String(lot["port"]) or not st["contracts"].has(it["contract_id"]):
                return _err("bad_reserved_item", String(iid))
        elif sname == "in_transit":
            if loc != String(it["carrier_id"]) or not st["carriers"].has(loc) or not st["contracts"].has(it["contract_id"]):
                return _err("bad_in_transit_item", String(iid))
        elif sname == "delivered":
            if loc != String(lot["destination"]):
                return _err("bad_delivered_loc", String(iid))
        lot_qty_sum[lid] = int(lot_qty_sum[lid]) + int(it["qty"])
        lot_cost_sum[lid] = float(lot_cost_sum[lid]) + float(it["cost_total"])
        lot_freight_sum[lid] = float(lot_freight_sum[lid]) + float(it["paid_freight"])

    for lid in st["lots"].keys():
        var lot: Dictionary = st["lots"][lid]
        if int(lot_qty_sum[lid]) != int(lot["initial_qty"]):
            return _err("lot_qty_conservation", lid)
        if abs(float(lot_cost_sum[lid]) - float(lot["initial_cost_total"])) > EPS:
            return _err("lot_cost_conservation", lid)
        if abs(float(lot_freight_sum[lid]) - float(lot["initial_paid_freight"])) > EPS:
            # U1 has no delivery yet; U2 will check delivered reward allocation delta.
            return _err("lot_freight_conservation", lid)

    var cur_cash := 0.0
    for oid in st["owners"].keys():
        cur_cash += float(st["owners"][oid])
    for cid in st["carriers"].keys():
        cur_cash += float(st["carriers"][cid]["cash"])
    var escrow_sum := 0.0
    for ctid in st["contracts"].keys():
        escrow_sum += float(st["contracts"][ctid]["escrow_amount"])
    if abs((cur_cash + escrow_sum) - init_cash) > EPS:
        return _err("cash_conservation")

    return _ok()
