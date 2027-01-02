extends RefCounted

# M2-1: Independent owned-freight consignment ledger (RefCounted).
# Does NOT touch world.gd, Finance, mr4_trade, mr5b_dispatch, or game saves.

const SeaPlanner = preload("res://scripts/m2_scheduled_planner.gd")

const SCHEMA := "m2_owned_freight_v1"
const SCHEMA_VERSION := 1
const SCHEMA_VERSION_SEA := 2
const BASE_FEE := 3.0
const UNIT_DAY_FEE := 0.25
const EPS := 1e-7
const MAX_LOAD := 1000000000
const MAX_DAY := 10000000

const ITEM_STATES := ["owner_origin", "port_open", "reserved", "in_transit", "delivered"]
const ITEM_STATES_SEA := ["owner_origin", "sea_wait", "sea_onboard", "sea_handling", "port_open", "reserved", "in_transit", "delivered"]
const TRIP_STATES := ["loading", "in_transit", "closed"]
const CONTRACT_STATES := ["reserved", "in_transit", "delivered"]
const SAIL_STATES := ["sailing", "handling", "completed"]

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

    var has_sea := cfg.has("sea")
    if typeof(cfg["routes"]) != TYPE_ARRAY:
        return _err("invalid_routes")
    if not has_sea and (cfg["routes"] as Array).is_empty():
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

    var sea_norm := {}
    if has_sea:
        var sea_chk := SeaPlanner.validate_sea_config(cfg["sea"], loc_set, routes, init_day)
        if not sea_chk["ok"]:
            return sea_chk
        sea_norm = sea_chk["sea"]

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

    if typeof(cfg["carriers"]) != TYPE_DICTIONARY:
        return _err("invalid_carriers")
    if not has_sea and (cfg["carriers"] as Dictionary).is_empty():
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
        for lk in ["lot_id", "owner", "pid", "qty", "cost_total", "location", "origin", "destination"]:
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
        for loc_field in ["location", "origin", "destination"]:
            if not _is_nonempty_str(l[loc_field]) or not loc_set.has(String(l[loc_field])):
                return _err("unknown_lot_location", loc_field)
        var orig := String(l["origin"])
        var dst := String(l["destination"])
        var cur_loc := String(l["location"])
        var avail_day := init_day
        if l.has("available_day"):
            if not _is_strict_int(l["available_day"]) or int(l["available_day"]) < 0 or int(l["available_day"]) > MAX_DAY:
                return _err("invalid_lot_available_day", lid)
            avail_day = int(l["available_day"])

        var lot_mode := "land"
        if l.has("mode"):
            if not _is_nonempty_str(l["mode"]):
                return _err("invalid_lot_mode", lid)
            lot_mode = String(l["mode"])
        if lot_mode != "land" and lot_mode != "sea":
            return _err("invalid_lot_mode", lid)
        if lot_mode == "sea" and not has_sea:
            return _err("sea_lot_without_sea_config", lid)

        if lot_mode == "land":
            if not l.has("port") or not _is_nonempty_str(l["port"]) or not loc_set.has(String(l["port"])):
                return _err("unknown_lot_location", "port")
            var port := String(l["port"])
            if cur_loc != orig and cur_loc != port:
                return _err("invalid_initial_lot_location", lid)
            if port == dst:
                return _err("self_route_waybill", lid)
            var rkey := "%s->%s" % [port, dst]
            if not routes.has(rkey):
                return _err("missing_waybill_route", rkey)
            var lot_entry := {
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
            }
            if has_sea:
                lot_entry["mode"] = "land"
                lot_entry["sea_port"] = ""
                lot_entry["sea_dest"] = ""
            lots.append(lot_entry)
        else:
            if not l.has("sea_port") or not l.has("sea_dest"):
                return _err("missing_sea_lot_field", lid)
            if not _is_nonempty_str(l["sea_port"]) or not _is_nonempty_str(l["sea_dest"]):
                return _err("invalid_sea_lot_port", lid)
            var sport := String(l["sea_port"])
            var sdest := String(l["sea_dest"])
            var pa: String = String(sea_norm["port_a"])
            var pb: String = String(sea_norm["port_b"])
            var valid_leg := (sport == pa and sdest == pb) or (sport == pb and sdest == pa)
            if not valid_leg:
                return _err("unsupported_sea_lot_leg", lid)
            if cur_loc != orig and cur_loc != sport:
                return _err("invalid_initial_lot_location", lid)
            var land_port := ""
            if dst != sdest:
                land_port = sdest
                var lrkey := "%s->%s" % [sdest, dst]
                if not routes.has(lrkey):
                    return _err("missing_followup_land_route", lrkey)
            if l.has("port") and typeof(l["port"]) == TYPE_STRING and not String(l["port"]).is_empty() and String(l["port"]) != land_port:
                return _err("invalid_sea_lot_land_port", lid)
            lots.append({
                "lot_id": lid,
                "mode": "sea",
                "owner": String(l["owner"]),
                "pid": String(l["pid"]),
                "qty": int(l["qty"]),
                "cost_total": float(l["cost_total"]),
                "paid_freight": paid_f,
                "location": cur_loc,
                "origin": orig,
                "sea_port": sport,
                "sea_dest": sdest,
                "port": land_port,
                "destination": dst,
                "available_day": avail_day,
            })

    lots.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
        return String(a["lot_id"]) < String(b["lot_id"])
    )

    var sver := SCHEMA_VERSION
    if has_sea:
        sver = SCHEMA_VERSION_SEA
    var normalized := {
        "schema": SCHEMA,
        "schema_version": sver,
        "day": init_day,
        "locations": locations,
        "routes": routes,
        "products": products,
        "owners": owners,
        "carriers": carriers,
        "lots": lots,
    }
    if has_sea:
        normalized["sea"] = sea_norm
    return _ok({"config": normalized})


func configure(config: Variant) -> Dictionary:
    if _configured:
        return _err("already_initialized")
    var check := _validate_and_normalize_config(config)
    if not check["ok"]:
        return check
    var norm: Dictionary = check["config"]
    var has_sea := norm.has("sea")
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
    if has_sea:
        var first_day: int = int(norm["sea"]["first_day"])
        var init_day: int = int(norm["day"])
        var last_m_day: int = init_day
        if init_day >= first_day:
            last_m_day = first_day - 1
        st["sea"] = {
            "last_morning_day": last_m_day,
            "owner_cash": 0.0,
            "next_sea_seq": 1,
            "sailings": {},
        }
    for l in norm["lots"]:
        var lid: String = l["lot_id"]
        var lot_rec := {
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
        if has_sea:
            lot_rec["mode"] = String(l["mode"])
            lot_rec["sea_port"] = String(l["sea_port"])
            lot_rec["sea_dest"] = String(l["sea_dest"])
        st["lots"][lid] = lot_rec
        var item_id := _fmt_id("IT", int(st["counters"]["next_item_id"]))
        st["counters"]["next_item_id"] = int(st["counters"]["next_item_id"]) + 1
        var item_rec := {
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
        if has_sea:
            item_rec["sea_seq"] = 0
            item_rec["sea_deposit_day"] = -1
            item_rec["sea_sail_id"] = ""
            item_rec["port_ready_day"] = -1
            item_rec["delivered_day"] = -1
        st["items"][item_id] = item_rec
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


func _check_op_prelude(op_id: Variant, expected_version: Variant, day: Variant, payload_hash: String, allow_day_advance: bool = false) -> Dictionary:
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
    if _is_sea_mode() and not allow_day_advance and int(day) > int(_state["day"]):
        return _err("unprocessed_morning_day")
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
    if String(lot.get("mode", "land")) == "sea":
        return _err("use_deposit_sea", lid)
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


func _is_sea_mode() -> bool:
    return _configured and _initial_config.has("sea")


func _get_or_create_land_post(cand: Dictionary, oid: String, pid: String, port: String, dst: String, days: int) -> String:
    var pkey := _post_group_key(oid, pid, port, dst, days)
    if cand["post_keys"].has(pkey):
        return String(cand["post_keys"][pkey])
    var pnum: int = int(cand["counters"]["next_post_id"])
    cand["counters"]["next_post_id"] = pnum + 1
    var post_id := _fmt_id("POST", pnum)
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
    return post_id


func deposit_sea(op_id: Variant, expected_version: Variant, day: Variant, owner_id: Variant, lot_id: Variant, qty: Variant, fault: String = "") -> Dictionary:
    var p_dict := {
        "op": "deposit_sea",
        "day": day,
        "owner_id": owner_id,
        "lot_id": lot_id,
        "qty": qty,
    }
    var p_hash := _hash_dict(p_dict)
    var pre := _check_op_prelude(op_id, expected_version, day, p_hash)
    if pre.has("ok") and not pre["ok"]:
        return pre
    if pre.get("status") == "replay":
        return pre["result"]
    if not _is_sea_mode():
        return _err("sea_mode_not_enabled")

    if not _is_nonempty_str(owner_id) or not _is_nonempty_str(lot_id):
        return _err("invalid_id")
    if not _is_strict_int(qty) or int(qty) <= 0:
        return _err("invalid_qty")

    var oid := String(owner_id)
    var lid := String(lot_id)
    var req_qty := int(qty)
    var cur_day := int(day)
    if not _state["lots"].has(lid):
        return _err("unknown_lot", lid)
    var lot: Dictionary = _state["lots"][lid]
    if String(lot.get("mode", "land")) != "sea":
        return _err("not_a_sea_lot", lid)
    if String(lot["owner"]) != oid:
        return _err("wrong_owner", oid)
    if cur_day < int(lot["available_day"]):
        return _err("lot_not_ready", lid)
    var prod_id: String = String(lot["pid"])
    var p_size: int = int(_initial_config["products"][prod_id]["size"])
    var cap: int = int(_initial_config["sea"]["capacity"])
    if p_size <= 0 or p_size > cap:
        return _err("item_size_exceeds_capacity", prod_id)

    var cand := _clone_state()
    var origin_items := []
    for iid in cand["items"].keys():
        var it: Dictionary = cand["items"][iid]
        if String(it["lot_id"]) == lid and String(it["state"]) == "owner_origin":
            origin_items.append(it)
    origin_items.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
        return String(a["item_id"]) < String(b["item_id"])
    )
    var avail_qty := 0
    for it in origin_items:
        avail_qty += int(it["qty"])
    if req_qty > avail_qty:
        return _err("insufficient_owner_stock", lid)

    var sea_seq: int = int(cand["sea"]["next_sea_seq"])
    cand["sea"]["next_sea_seq"] = sea_seq + 1
    var sport: String = String(lot["sea_port"])
    var rem_to_take := req_qty
    var moved_ids := []
    for it in origin_items:
        if rem_to_take <= 0:
            break
        var take := mini(rem_to_take, int(it["qty"]))
        var sp := _split_item(cand, String(it["item_id"]), take)
        if not sp["ok"]:
            return sp
        var tid: String = String(sp["take_id"])
        var tit: Dictionary = cand["items"][tid]
        tit["state"] = "sea_wait"
        tit["location"] = sport
        tit["carrier_id"] = ""
        tit["post_id"] = ""
        tit["contract_id"] = ""
        tit["trip_id"] = ""
        tit["sea_seq"] = sea_seq
        tit["sea_deposit_day"] = cur_day
        tit["sea_sail_id"] = ""
        tit["port_ready_day"] = -1
        tit["delivered_day"] = -1
        tit["available_day"] = int(lot["available_day"])
        moved_ids.append(tid)
        rem_to_take -= take

    if not fault.is_empty():
        return _err("fault_injected", fault)

    return _commit_candidate(
        cand,
        String(op_id),
        p_hash,
        cur_day,
        "deposit_sea",
        {
            "owner": oid,
            "lot_id": lid,
            "sea_port": sport,
            "qty": req_qty,
            "sea_seq": sea_seq,
            "deposit_day": cur_day,
            "available_day": int(lot["available_day"]),
            "item_ids": moved_ids,
        },
        {
            "lot_id": lid,
            "sea_port": sport,
            "qty": req_qty,
            "sea_seq": sea_seq,
            "deposit_day": cur_day,
            "available_day": int(lot["available_day"]),
            "item_ids": moved_ids,
        }
    )


func advance_morning(op_id: Variant, expected_version: Variant, day: Variant, fault: String = "") -> Dictionary:
    var p_dict := {
        "op": "advance_morning",
        "day": day,
    }
    var p_hash := _hash_dict(p_dict)
    var pre := _check_op_prelude(op_id, expected_version, day, p_hash, true)
    if pre.has("ok") and not pre["ok"]:
        return pre
    if pre.get("status") == "replay":
        return pre["result"]
    if not _is_sea_mode():
        return _err("sea_mode_not_enabled")

    var cur_day := int(day)
    var last_m_day: int = int(_state["sea"]["last_morning_day"])
    if cur_day <= last_m_day:
        return _err("duplicate_or_past_morning_day")
    if cur_day > last_m_day + 1:
        return _err("skipped_morning_day")

    var sea_cfg: Dictionary = _initial_config["sea"]
    var events: Array = SeaPlanner.get_morning_events(sea_cfg, cur_day)
    var cand := _clone_state()
    var released_to_land := []
    var released_direct := []
    var arrived_sails := []
    var departed_sails := []

    for ev in events:
        var action: String = String(ev["action"])
        var sail_key: String = String(ev["sail_key"])
        if action == "complete_handling":
            if not cand["sea"]["sailings"].has(sail_key):
                return _err("missing_sailing_for_release", sail_key)
            var sail: Dictionary = cand["sea"]["sailings"][sail_key]
            if String(sail["state"]) != "handling":
                return _err("sailing_not_handling", sail_key)
            var arr_port: String = String(ev["arrival_port"])
            var h_items := []
            for iid in cand["items"].keys():
                var it: Dictionary = cand["items"][iid]
                if String(it["state"]) == "sea_handling" and String(it["sea_sail_id"]) == sail_key:
                    h_items.append(it)
            h_items.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
                if int(a["sea_seq"]) != int(b["sea_seq"]):
                    return int(a["sea_seq"]) < int(b["sea_seq"])
                return String(a["item_id"]) < String(b["item_id"])
            )
            for it in h_items:
                var iid_s: String = String(it["item_id"])
                var lid: String = String(it["lot_id"])
                var lot: Dictionary = cand["lots"][lid]
                var dst: String = String(lot["destination"])
                if dst != arr_port:
                    var rkey := "%s->%s" % [arr_port, dst]
                    if not _initial_config["routes"].has(rkey):
                        return _err("missing_followup_land_route", rkey)
                    var land_days: int = int(_initial_config["routes"][rkey])
                    var post_id := _get_or_create_land_post(cand, String(lot["owner"]), String(lot["pid"]), arr_port, dst, land_days)
                    var seq_num: int = int(cand["counters"]["next_seq"])
                    cand["counters"]["next_seq"] = seq_num + 1
                    it["state"] = "port_open"
                    it["location"] = arr_port
                    it["post_id"] = post_id
                    it["seq"] = seq_num
                    it["available_day"] = cur_day
                    it["port_ready_day"] = cur_day
                    it["carrier_id"] = ""
                    it["contract_id"] = ""
                    it["trip_id"] = ""
                    released_to_land.append({
                        "sail_key": sail_key,
                        "item_id": iid_s,
                        "lot_id": lid,
                        "post_id": post_id,
                        "qty": int(it["qty"]),
                        "seq": seq_num,
                        "release_day": cur_day,
                    })
                else:
                    it["state"] = "delivered"
                    it["location"] = arr_port
                    it["post_id"] = ""
                    it["carrier_id"] = ""
                    it["contract_id"] = ""
                    it["trip_id"] = ""
                    it["delivered_day"] = cur_day
                    released_direct.append({
                        "sail_key": sail_key,
                        "item_id": iid_s,
                        "lot_id": lid,
                        "location": arr_port,
                        "qty": int(it["qty"]),
                        "release_day": cur_day,
                    })
            if fault == "after_handling_before_post":
                return _err("fault_injected", fault)
            sail["state"] = "completed"
        elif action == "arrive_handle":
            if not cand["sea"]["sailings"].has(sail_key):
                return _err("missing_sailing_for_arrival", sail_key)
            var sail: Dictionary = cand["sea"]["sailings"][sail_key]
            if String(sail["state"]) != "sailing":
                return _err("sailing_not_in_transit", sail_key)
            var arr_port: String = String(ev["arrival_port"])
            var arr_qty := 0
            for iid in cand["items"].keys():
                var it: Dictionary = cand["items"][iid]
                if String(it["state"]) == "sea_onboard" and String(it["sea_sail_id"]) == sail_key:
                    it["state"] = "sea_handling"
                    it["location"] = arr_port
                    arr_qty += int(it["qty"])
            sail["state"] = "handling"
            arrived_sails.append({
                "sail_key": sail_key,
                "arrival_port": arr_port,
                "arrival_day": cur_day,
                "qty": arr_qty,
                "release_day": int(ev["release_day"]),
            })
        elif action == "depart":
            if cand["sea"]["sailings"].has(sail_key):
                return _err("sailing_already_processed", sail_key)
            var from_port: String = String(ev["from_port"])
            var to_port: String = String(ev["to_port"])
            var cap: int = int(sea_cfg["capacity"])
            var sail_days: int = int(sea_cfg["sail_days"])
            var rate: float = float(sea_cfg["rate_per_size_day"])
            var waiting := []
            for iid in cand["items"].keys():
                var it: Dictionary = cand["items"][iid]
                if String(it["state"]) == "sea_wait" and String(it["location"]) == from_port and int(it["sea_deposit_day"]) < cur_day:
                    var lid: String = String(it["lot_id"])
                    var lot: Dictionary = cand["lots"][lid]
                    waiting.append({
                        "item_id": String(iid),
                        "lot_id": lid,
                        "owner": String(lot["owner"]),
                        "pid": String(lot["pid"]),
                        "qty": int(it["qty"]),
                        "sea_seq": int(it["sea_seq"]),
                    })
            var cash_snap: Dictionary = (cand["owners"] as Dictionary).duplicate(true)
            var plan := SeaPlanner.plan_stowage(waiting, cash_snap, _initial_config["products"], cap, sail_days, rate)
            if not plan["ok"]:
                return plan
            if fault == "after_stowage":
                return _err("fault_injected", fault)

            # Ledger re-verification of planner output before charging or moving stock
            var plan_load: int = int(plan["load_units"])
            if plan_load < 0 or plan_load > cap:
                return _err("sea_over_capacity", sail_key)
            var charges: Dictionary = plan["charges_by_owner"]
            var sum_charges := 0.0
            for raw_oid in charges.keys():
                var oid: String = String(raw_oid)
                if not cand["owners"].has(oid):
                    return _err("unknown_charge_owner", oid)
                var fee_o: float = float(charges[oid])
                if not is_finite(fee_o) or fee_o < 0.0:
                    return _err("invalid_sea_charge", oid)
                if fee_o > 0.0 and float(cash_snap[oid]) < -EPS:
                    return _err("charged_negative_owner", oid)
                sum_charges += fee_o
            if abs(sum_charges - float(plan["total_fee"])) > EPS:
                return _err("sea_charge_total_mismatch", sail_key)

            # Single departure-time charge per owner (allows temporary deficit iff cash_snap >= 0)
            for raw_oid in charges.keys():
                var oid: String = String(raw_oid)
                var fee_o: float = float(charges[oid])
                var next_cash: float = float(cand["owners"][oid]) - fee_o
                if next_cash < 0.0 and next_cash >= -1e-12:
                    next_cash = 0.0
                cand["owners"][oid] = next_cash
            cand["sea"]["owner_cash"] = float(cand["sea"]["owner_cash"]) + sum_charges
            if fault == "after_charge":
                return _err("fault_injected", fault)

            var loaded_records := []
            for raw_sel in plan["selected"]:
                var sel: Dictionary = raw_sel
                var src_iid: String = String(sel["item_id"])
                var take_qty: int = int(sel["qty"])
                var fee_it: float = float(sel["fee"])
                var sp := _split_item(cand, src_iid, take_qty)
                if not sp["ok"]:
                    return sp
                var boarded_id: String = String(sp["take_id"])
                var bit: Dictionary = cand["items"][boarded_id]
                bit["state"] = "sea_onboard"
                bit["location"] = sail_key
                bit["sea_sail_id"] = sail_key
                bit["paid_freight"] = float(bit["paid_freight"]) + fee_it
                loaded_records.append({
                    "item_id": boarded_id,
                    "source_item_id": src_iid,
                    "lot_id": String(sel["lot_id"]),
                    "owner": String(sel["owner"]),
                    "pid": String(sel["pid"]),
                    "qty": take_qty,
                    "size": int(sel["size"]),
                    "load_units": int(sel["load_units"]),
                    "fee": fee_it,
                    "sea_seq": int(sel["sea_seq"]),
                })

            var sail_rec := {
                "sail_key": sail_key,
                "from_port": from_port,
                "to_port": to_port,
                "depart_day": cur_day,
                "cutoff_day": cur_day - 1,
                "arrival_day": int(ev["arrival_day"]),
                "release_day": int(ev["release_day"]),
                "state": "sailing",
                "capacity": cap,
                "load_units": plan_load,
                "total_fee": sum_charges,
                "charges_by_owner": charges.duplicate(true),
                "owner_cash_snapshot": cash_snap.duplicate(true),
                "loaded_items": loaded_records,
                "skipped_items": (plan["skipped"] as Array).duplicate(true),
            }
            cand["sea"]["sailings"][sail_key] = sail_rec
            departed_sails.append({
                "sail_key": sail_key,
                "from_port": from_port,
                "to_port": to_port,
                "depart_day": cur_day,
                "arrival_day": int(ev["arrival_day"]),
                "release_day": int(ev["release_day"]),
                "load_units": plan_load,
                "total_fee": sum_charges,
                "charges_by_owner": charges.duplicate(true),
                "owner_cash_snapshot": cash_snap.duplicate(true),
            })

    cand["sea"]["last_morning_day"] = cur_day
    if fault == "after_post_before_commit" or fault == "replan_fail" or (not fault.is_empty() and fault != "after_stowage" and fault != "after_charge" and fault != "after_handling_before_post"):
        return _err("fault_injected", fault)

    return _commit_candidate(
        cand,
        String(op_id),
        p_hash,
        cur_day,
        "advance_morning",
        {
            "day": cur_day,
            "released_to_land": released_to_land,
            "released_direct": released_direct,
            "arrived": arrived_sails,
            "departed": departed_sails,
        },
        {
            "day": cur_day,
            "released_to_land": released_to_land,
            "released_direct": released_direct,
            "arrived": arrived_sails,
            "departed": departed_sails,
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
        if _is_sea_mode():
            it["delivered_day"] = cur_day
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
    var out := {
        "version": int(_state["version"]),
        "day": int(_state["day"]),
        "total_qty": total_qty,
        "total_cost": total_cost,
        "total_paid_freight": total_paid_freight,
        "by_state": by_state,
        "by_location": by_location,
    }
    if _is_sea_mode():
        out["sea_owner_cash"] = float(_state["sea"]["owner_cash"])
    return _ok(out)


func get_sea_owner_cash() -> float:
    if not _is_sea_mode():
        return NAN
    return float(_state["sea"]["owner_cash"])


func get_sea_sailings() -> Array:
    if not _is_sea_mode():
        return []
    var out := []
    var keys: Array = (_state["sea"]["sailings"] as Dictionary).keys()
    keys.sort()
    for k in keys:
        out.append((_state["sea"]["sailings"][k] as Dictionary).duplicate(true))
    out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
        if int(a["depart_day"]) != int(b["depart_day"]):
            return int(a["depart_day"]) < int(b["depart_day"])
        return String(a["sail_key"]) < String(b["sail_key"])
    )
    return out


func get_schedule_view(from_day: int = -1, count: int = 4) -> Dictionary:
    if not _is_sea_mode():
        return _err("sea_mode_not_enabled")
    var qday: int = from_day
    if qday < 0:
        qday = int(_state["day"])
    return _ok({
        "query_day": qday,
        "last_morning_day": int(_state["sea"]["last_morning_day"]),
        "sailings": SeaPlanner.get_schedule_view(_initial_config["sea"], qday, count),
    })


func get_port_preview(port_id: String, day: int = -1) -> Dictionary:
    if not _is_sea_mode():
        return _err("sea_mode_not_enabled")
    var qday: int = day
    if qday < 0:
        qday = int(_state["day"])
    var items_out := []
    var total_qty := 0
    var sail_keys := []
    var sail_seen := {}
    for raw_sk in (_state["sea"]["sailings"] as Dictionary).keys():
        var sail: Dictionary = _state["sea"]["sailings"][raw_sk]
        if String(sail["state"]) != "handling" or String(sail["to_port"]) != port_id:
            continue
        if qday < int(sail["arrival_day"]) or qday >= int(sail["release_day"]):
            continue
        var sk: String = String(raw_sk)
        if not sail_seen.has(sk):
            sail_seen[sk] = true
            sail_keys.append(sk)
    sail_keys.sort()
    if not sail_keys.is_empty():
        for iid in _state["items"].keys():
            var it: Dictionary = _state["items"][iid]
            if String(it["state"]) != "sea_handling":
                continue
            var sk: String = String(it["sea_sail_id"])
            if not sail_seen.has(sk):
                continue
            var lot: Dictionary = _state["lots"][it["lot_id"]]
            var dst: String = String(lot["destination"])
            var q: int = int(it["qty"])
            total_qty += q
            items_out.append({
                "item_id": String(it["item_id"]),
                "lot_id": String(it["lot_id"]),
                "sail_key": sk,
                "owner": String(lot["owner"]),
                "pid": String(lot["pid"]),
                "qty": q,
                "destination": dst,
                "will_post_land": dst != port_id,
                "release_day": int(_state["sea"]["sailings"][sk]["release_day"]),
            })
        items_out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
            return String(a["item_id"]) < String(b["item_id"])
        )
    return _ok({
        "port_id": port_id,
        "query_day": qday,
        "preview_visible": not sail_keys.is_empty(),
        "sail_keys": sail_keys,
        "total_qty": total_qty,
        "items": items_out,
    })


func get_sea_wait_queue(port_id: String = "", query_day: int = -1) -> Dictionary:
    if not _is_sea_mode():
        return _err("sea_mode_not_enabled")
    var qday: int = query_day
    if qday < 0:
        qday = int(_state["day"])
    var rows := []
    var total_qty := 0
    var total_cost := 0.0
    for iid in _state["items"].keys():
        var it: Dictionary = _state["items"][iid]
        if String(it["state"]) != "sea_wait":
            continue
        if not port_id.is_empty() and String(it["location"]) != port_id:
            continue
        var lot: Dictionary = _state["lots"][it["lot_id"]]
        var dep_day: int = int(it["sea_deposit_day"])
        var q: int = int(it["qty"])
        var c: float = float(it["cost_total"])
        total_qty += q
        total_cost += c
        rows.append({
            "item_id": String(it["item_id"]),
            "lot_id": String(it["lot_id"]),
            "owner": String(lot["owner"]),
            "pid": String(lot["pid"]),
            "sea_port": String(it["location"]),
            "sea_dest": String(lot["sea_dest"]),
            "destination": String(lot["destination"]),
            "qty": q,
            "cost_total": c,
            "paid_freight": float(it["paid_freight"]),
            "sea_seq": int(it["sea_seq"]),
            "sea_deposit_day": dep_day,
            "wait_days": maxi(0, qday - dep_day),
        })
    rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
        if int(a["sea_seq"]) != int(b["sea_seq"]):
            return int(a["sea_seq"]) < int(b["sea_seq"])
        return String(a["item_id"]) < String(b["item_id"])
    )
    return _ok({
        "port_id": port_id,
        "query_day": qday,
        "total_qty": total_qty,
        "total_cost": total_cost,
        "items": rows,
    })


func get_land_wait_summary(port_id: String = "", query_day: int = -1) -> Dictionary:
    if not _configured:
        return _err("not_initialized")
    var qday: int = query_day
    if qday < 0:
        qday = int(_state["day"])
    var rows := []
    var total_qty := 0
    var total_cost := 0.0
    for iid in _state["items"].keys():
        var it: Dictionary = _state["items"][iid]
        if String(it["state"]) != "port_open":
            continue
        if not port_id.is_empty() and String(it["location"]) != port_id:
            continue
        var lot: Dictionary = _state["lots"][it["lot_id"]]
        var rday: int = int(it["available_day"])
        if it.has("port_ready_day") and int(it["port_ready_day"]) >= 0:
            rday = int(it["port_ready_day"])
        var q: int = int(it["qty"])
        var c: float = float(it["cost_total"])
        total_qty += q
        total_cost += c
        rows.append({
            "item_id": String(it["item_id"]),
            "lot_id": String(it["lot_id"]),
            "owner": String(lot["owner"]),
            "pid": String(lot["pid"]),
            "port": String(it["location"]),
            "destination": String(lot["destination"]),
            "post_id": String(it["post_id"]),
            "seq": int(it["seq"]),
            "qty": q,
            "cost_total": c,
            "paid_freight": float(it["paid_freight"]),
            "ready_day": rday,
            "wait_days": maxi(0, qday - rday),
        })
    rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
        if int(a["seq"]) != int(b["seq"]):
            return int(a["seq"]) < int(b["seq"])
        return String(a["item_id"]) < String(b["item_id"])
    )
    return _ok({
        "port_id": port_id,
        "query_day": qday,
        "total_qty": total_qty,
        "total_cost": total_cost,
        "items": rows,
    })


func get_local_port_status(port_id: String, query_day: int = -1) -> Dictionary:
    if not _is_sea_mode():
        return _err("sea_mode_not_enabled")
    return _ok({
        "port_id": port_id,
        "preview": get_port_preview(port_id, query_day),
        "sea_wait": get_sea_wait_queue(port_id, query_day),
        "land_wait": get_land_wait_summary(port_id, query_day),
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


static func _is_finite_num(v: Variant) -> bool:
    var t := typeof(v)
    if t != TYPE_INT and t != TYPE_FLOAT:
        return false
    return is_finite(float(v))


func _verify_state(st: Dictionary, norm: Dictionary) -> Dictionary:
    var has_sea := norm.has("sea")
    for req_k in ["version", "day", "owners", "carriers", "lots", "items", "posts", "post_keys", "trips", "contracts", "op_log", "history", "counters"]:
        if not st.has(req_k):
            return _err("missing_state_key", req_k)
    if has_sea and not st.has("sea"):
        return _err("missing_state_key", "sea")
    if not has_sea and st.has("sea"):
        return _err("unexpected_sea_state_in_v1")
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
        if not owners_d.has(oid):
            return _err("bad_owner_cash", oid)
        if has_sea:
            if not _is_finite_num(owners_d[oid]):
                return _err("bad_owner_cash", oid)
        elif not _is_finite_nonneg(owners_d[oid]):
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

    var sea_d := {}
    var sea_cfg := {}
    var sailings_d := {}
    var sea_owner_cash := 0.0
    var sea_last_m_day := -1
    var sea_init_m_day := -1
    var sea_next_seq := 1
    if has_sea:
        if typeof(st["sea"]) != TYPE_DICTIONARY:
            return _err("bad_sea_state_type")
        sea_d = st["sea"]
        sea_cfg = norm["sea"]
        for sk in ["last_morning_day", "owner_cash", "next_sea_seq", "sailings"]:
            if not sea_d.has(sk):
                return _err("missing_sea_state_key", sk)
        if not _is_strict_int(sea_d["last_morning_day"]) or not _is_strict_int(sea_d["next_sea_seq"]) or int(sea_d["next_sea_seq"]) < 1:
            return _err("bad_sea_counters")
        if not _is_finite_nonneg(sea_d["owner_cash"]):
            return _err("bad_sea_owner_cash")
        if typeof(sea_d["sailings"]) != TYPE_DICTIONARY:
            return _err("bad_sea_sailings_type")
        sea_last_m_day = int(sea_d["last_morning_day"])
        sea_init_m_day = int(norm["day"])
        if int(norm["day"]) >= int(sea_cfg["first_day"]):
            sea_init_m_day = int(sea_cfg["first_day"]) - 1
        if sea_last_m_day < sea_init_m_day or sea_last_m_day > cur_day:
            return _err("bad_sea_last_morning_day")
        if sea_last_m_day < int(norm["day"]):
            if cur_day != int(norm["day"]):
                return _err("sea_day_ahead_of_morning")
        elif cur_day != sea_last_m_day:
            return _err("sea_day_ahead_of_morning")
        sea_owner_cash = float(sea_d["owner_cash"])
        sea_next_seq = int(sea_d["next_sea_seq"])
        sailings_d = sea_d["sailings"]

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
    var lot_sea_freight := {}
    var branch_seen := {}
    for lid in norm_lots_map.keys():
        if not lots_d.has(lid):
            return _err("missing_lot", lid)
        var raw_sl: Variant = lots_d[lid]
        if typeof(raw_sl) != TYPE_DICTIONARY:
            return _err("bad_lot_entry", lid)
        var nl: Dictionary = norm_lots_map[lid]
        var sl: Dictionary = raw_sl
        for str_fk in ["lot_id", "owner", "pid", "initial_location", "origin", "destination"]:
            if not _has_nonempty_str(sl, str_fk):
                return _err("bad_lot_field_type", str_fk)
        if not _has_str_field(sl, "port"):
            return _err("bad_lot_field_type", "port")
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
        if has_sea:
            if not _has_nonempty_str(sl, "mode") or not _has_str_field(sl, "sea_port") or not _has_str_field(sl, "sea_dest"):
                return _err("bad_sea_lot_field_type", lid)
            if String(sl["mode"]) != String(nl["mode"]) or String(sl["sea_port"]) != String(nl["sea_port"]) or String(sl["sea_dest"]) != String(nl["sea_dest"]):
                return _err("lot_definition_tampered", lid)
        elif String(sl["port"]).is_empty():
            return _err("bad_lot_field_type", "port")
        if not next_branch_d.has(lid) or not _is_strict_int(next_branch_d[lid]) or int(next_branch_d[lid]) < 2:
            return _err("bad_branch_counter", lid)
        lot_qty_sum[lid] = 0
        lot_cost_sum[lid] = 0.0
        lot_freight_sum[lid] = 0.0
        lot_freight_delivered[lid] = 0.0
        lot_sea_freight[lid] = 0.0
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
    var deposit_sea_by_seq := {}
    var accept_day_by_item := {}
    var replay_owner_cash := owner_init.duplicate(true)
    var replay_m_day := sea_init_m_day
    var hist_departed_by_sail := {}
    var valid_ev_types := ["deposit", "accept", "depart", "deliver"]
    if has_sea:
        valid_ev_types = ["deposit", "deposit_sea", "advance_morning", "accept", "depart", "deliver"]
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
        if has_sea and ev_type != "advance_morning" and ev_day > maxi(replay_m_day, int(norm["day"])):
            return _err("history_unprocessed_morning_day", ev_id_str)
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
            deposit_avail_by_seq[d_seq] = {"lot_id": d_lid, "available_day": d_avail, "post_id": String(ev_data["post_id"]), "sea_sail_id": ""}
        elif ev_type == "deposit_sea":
            for sk_d in ["owner", "lot_id", "sea_port"]:
                if not _has_nonempty_str(ev_data, sk_d):
                    return _err("deposit_sea_history_bad_field", sk_d)
            for srk in ["lot_id", "sea_port"]:
                if not _has_nonempty_str(res, srk) or String(res[srk]) != String(ev_data[srk]):
                    return _err("deposit_sea_history_result_mismatch", srk)
            for sdi in ["sea_seq", "deposit_day", "available_day", "qty"]:
                if not ev_data.has(sdi) or not _is_strict_int(ev_data[sdi]) or not res.has(sdi) or not _is_strict_int(res[sdi]) or int(res[sdi]) != int(ev_data[sdi]):
                    return _err("deposit_sea_history_int_mismatch", sdi)
            var ds_lid: String = String(ev_data["lot_id"])
            if not lots_d.has(ds_lid):
                return _err("deposit_sea_history_unknown_lot", ds_lid)
            var ds_lot: Dictionary = lots_d[ds_lid]
            if String(ds_lot["mode"]) != "sea" or String(ds_lot["owner"]) != String(ev_data["owner"]) or String(ds_lot["sea_port"]) != String(ev_data["sea_port"]):
                return _err("deposit_sea_history_lot_mismatch", ds_lid)
            var ds_seq: int = int(ev_data["sea_seq"])
            var ds_dep_day: int = int(ev_data["deposit_day"])
            var ds_avail: int = int(ev_data["available_day"])
            var ds_qty: int = int(ev_data["qty"])
            if ds_seq <= 0 or ds_seq >= sea_next_seq or deposit_sea_by_seq.has(ds_seq):
                return _err("deposit_sea_history_bad_seq", str(ds_seq))
            if ds_dep_day != ev_day or ds_avail != int(ds_lot["available_day"]) or ds_dep_day < ds_avail or ds_qty <= 0:
                return _err("deposit_sea_history_bad_days_or_qty", ds_lid)
            deposit_sea_by_seq[ds_seq] = {"lot_id": ds_lid, "deposit_day": ds_dep_day, "available_day": ds_avail, "sea_port": String(ev_data["sea_port"])}
        elif ev_type == "advance_morning":
            if not ev_data.has("day") or not _is_strict_int(ev_data["day"]) or not res.has("day") or not _is_strict_int(res["day"]) \
                    or int(ev_data["day"]) != ev_day or int(res["day"]) != ev_day:
                return _err("morning_history_day_mismatch", ev_id_str)
            if ev_day != replay_m_day + 1:
                return _err("morning_history_non_continuous_day", ev_id_str)
            replay_m_day = ev_day
            for mk in ["released_to_land", "released_direct", "arrived", "departed"]:
                if not ev_data.has(mk) or typeof(ev_data[mk]) != TYPE_ARRAY:
                    return _err("morning_history_bad_array", mk)
            for raw_rel in ev_data["released_to_land"]:
                if typeof(raw_rel) != TYPE_DICTIONARY:
                    return _err("morning_history_bad_release_entry")
                var rel_d: Dictionary = raw_rel
                for rk_s in ["sail_key", "item_id", "lot_id", "post_id"]:
                    if not _has_nonempty_str(rel_d, rk_s):
                        return _err("morning_history_bad_release_field", rk_s)
                for rk_i in ["qty", "seq", "release_day"]:
                    if not rel_d.has(rk_i) or not _is_strict_int(rel_d[rk_i]):
                        return _err("morning_history_bad_release_int", rk_i)
                var rl_seq: int = int(rel_d["seq"])
                if rl_seq <= 0 or rl_seq >= int(ctrs["next_seq"]) or deposit_avail_by_seq.has(rl_seq):
                    return _err("morning_history_bad_release_seq", str(rl_seq))
                if int(rel_d["release_day"]) != ev_day or int(rel_d["qty"]) <= 0:
                    return _err("morning_history_bad_release_day", ev_id_str)
                deposit_avail_by_seq[rl_seq] = {
                    "lot_id": String(rel_d["lot_id"]),
                    "available_day": ev_day,
                    "post_id": String(rel_d["post_id"]),
                    "sea_sail_id": String(rel_d["sail_key"]),
                }
            for raw_dep in ev_data["departed"]:
                if typeof(raw_dep) != TYPE_DICTIONARY:
                    return _err("morning_history_bad_depart_entry")
                var dep_d: Dictionary = raw_dep
                if not _has_nonempty_str(dep_d, "sail_key"):
                    return _err("morning_history_bad_sail_key")
                var dsk: String = String(dep_d["sail_key"])
                if hist_departed_by_sail.has(dsk):
                    return _err("duplicate_history_sailing", dsk)
                if not dep_d.has("charges_by_owner") or typeof(dep_d["charges_by_owner"]) != TYPE_DICTIONARY \
                        or not dep_d.has("owner_cash_snapshot") or typeof(dep_d["owner_cash_snapshot"]) != TYPE_DICTIONARY:
                    return _err("morning_history_bad_depart_cash", dsk)
                var d_snap: Dictionary = dep_d["owner_cash_snapshot"]
                if d_snap.size() != replay_owner_cash.size():
                    return _err("morning_history_snapshot_size_mismatch", dsk)
                for oid in replay_owner_cash.keys():
                    if not d_snap.has(oid) or not _is_finite_num(d_snap[oid]):
                        return _err("morning_history_bad_snapshot_owner", oid)
                    if abs(float(d_snap[oid]) - float(replay_owner_cash[oid])) > EPS:
                        return _err("ungrounded_owner_cash_snapshot", dsk)
                var d_charges: Dictionary = dep_d["charges_by_owner"]
                for raw_coid in d_charges.keys():
                    if typeof(raw_coid) != TYPE_STRING or not replay_owner_cash.has(String(raw_coid)):
                        return _err("morning_history_unknown_charge_owner", dsk)
                    var coid: String = String(raw_coid)
                    if not _is_finite_nonneg(d_charges[coid]):
                        return _err("morning_history_bad_charge_amount", coid)
                    var fee_val: float = float(d_charges[coid])
                    if fee_val > 0.0 and float(replay_owner_cash[coid]) < -EPS:
                        return _err("charged_already_negative_owner", coid)
                    replay_owner_cash[coid] = float(replay_owner_cash[coid]) - fee_val
                hist_departed_by_sail[dsk] = dep_d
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
            if has_sea:
                if not ev_data.has("delta_reward") or not _is_finite_nonneg(ev_data["delta_reward"]):
                    return _err("accept_history_bad_delta_reward", ev_id_str)
                var apid: String = String(ev_data["post_id"])
                if not posts_d.has(apid) or typeof(posts_d[apid]) != TYPE_DICTIONARY or not _has_nonempty_str(posts_d[apid], "owner"):
                    return _err("accept_history_unknown_post", apid)
                var aoid: String = String(posts_d[apid]["owner"])
                if not replay_owner_cash.has(aoid):
                    return _err("accept_history_unknown_owner", aoid)
                var rew_d: float = float(ev_data["delta_reward"])
                if float(replay_owner_cash[aoid]) + 1e-12 < rew_d:
                    return _err("accept_history_insufficient_cash", aoid)
                replay_owner_cash[aoid] = float(replay_owner_cash[aoid]) - rew_d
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

    if has_sea and replay_m_day != sea_last_m_day:
        return _err("morning_day_history_mismatch")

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

    # Verify sea sailings (phase, uniqueness, capacity, fee, cutoff, cash snapshot, history match)
    var sea_spent_by_owner := {}
    for oid in owners_d.keys():
        sea_spent_by_owner[oid] = 0.0
    var sea_fee_total := 0.0
    var sail_live_load := {}
    var sail_expected_lot_qty := {}
    if has_sea:
        var pa: String = String(sea_cfg["port_a"])
        var pb: String = String(sea_cfg["port_b"])
        var first_day: int = int(sea_cfg["first_day"])
        var period: int = int(sea_cfg["period"])
        var sail_days: int = int(sea_cfg["sail_days"])
        var handle_days: int = int(sea_cfg["handle_days"])
        var cap_cfg: int = int(sea_cfg["capacity"])
        var rate_cfg: float = float(sea_cfg["rate_per_size_day"])
        if sailings_d.size() != hist_departed_by_sail.size():
            return _err("sea_sailings_history_count_mismatch")
        for raw_sk in sailings_d.keys():
            if typeof(raw_sk) != TYPE_STRING or not _is_nonempty_str(raw_sk):
                return _err("bad_sail_key_type")
            var sk: String = String(raw_sk)
            var raw_sail: Variant = sailings_d[sk]
            if typeof(raw_sail) != TYPE_DICTIONARY:
                return _err("bad_sailing_entry", sk)
            var sail: Dictionary = raw_sail
            for ssk in ["sail_key", "from_port", "to_port", "state"]:
                if not _has_nonempty_str(sail, ssk):
                    return _err("bad_sailing_field_type", ssk)
            if String(sail["sail_key"]) != sk:
                return _err("sail_key_mismatch", sk)
            var fp: String = String(sail["from_port"])
            var tp: String = String(sail["to_port"])
            var valid_dir := (fp == pa and tp == pb) or (fp == pb and tp == pa)
            if not valid_dir:
                return _err("invalid_sailing_direction", sk)
            for sik in ["depart_day", "cutoff_day", "arrival_day", "release_day", "capacity", "load_units"]:
                if not sail.has(sik) or not _is_strict_int(sail[sik]):
                    return _err("bad_sailing_int_field", sik)
            var dep_day: int = int(sail["depart_day"])
            var cut_day: int = int(sail["cutoff_day"])
            var arr_day: int = int(sail["arrival_day"])
            var rel_day: int = int(sail["release_day"])
            if sk != SeaPlanner.make_sail_key(fp, tp, dep_day):
                return _err("sail_key_format_mismatch", sk)
            if dep_day < first_day or dep_day > sea_last_m_day:
                return _err("sailing_depart_day_out_of_range", sk)
            var rel_phase: int = (dep_day - first_day) % period
            if fp == pa and rel_phase != 0:
                return _err("sailing_phase_mismatch", sk)
            if fp == pb and rel_phase != (sail_days + handle_days):
                return _err("sailing_phase_mismatch", sk)
            if cut_day != dep_day - 1 or arr_day != dep_day + sail_days or rel_day != arr_day + handle_days:
                return _err("sailing_timetable_mismatch", sk)
            var exp_state := "sailing"
            if sea_last_m_day >= rel_day:
                exp_state = "completed"
            elif sea_last_m_day >= arr_day:
                exp_state = "handling"
            if String(sail["state"]) != exp_state or not SAIL_STATES.has(exp_state):
                return _err("sailing_state_phase_mismatch", sk)
            if int(sail["capacity"]) != cap_cfg:
                return _err("sailing_capacity_tampered", sk)
            if int(sail["load_units"]) < 0 or int(sail["load_units"]) > cap_cfg:
                return _err("sailing_over_capacity", sk)
            if not sail.has("total_fee") or not _is_finite_nonneg(sail["total_fee"]):
                return _err("bad_sailing_total_fee", sk)
            if not sail.has("charges_by_owner") or typeof(sail["charges_by_owner"]) != TYPE_DICTIONARY \
                    or not sail.has("owner_cash_snapshot") or typeof(sail["owner_cash_snapshot"]) != TYPE_DICTIONARY \
                    or not sail.has("loaded_items") or typeof(sail["loaded_items"]) != TYPE_ARRAY \
                    or not sail.has("skipped_items") or typeof(sail["skipped_items"]) != TYPE_ARRAY:
                return _err("bad_sailing_collections", sk)
            if not hist_departed_by_sail.has(sk):
                return _err("orphan_sailing_not_in_history", sk)
            var hdep: Dictionary = hist_departed_by_sail[sk]
            var s_charges: Dictionary = sail["charges_by_owner"]
            var h_charges: Dictionary = hdep["charges_by_owner"]
            if s_charges.size() != h_charges.size():
                return _err("sailing_charges_history_mismatch", sk)

            var calc_load := 0
            var calc_fee := 0.0
            var owner_fee_sum := {}
            var lot_q_map := {}
            var prev_seq := -1
            for raw_li in sail["loaded_items"]:
                if typeof(raw_li) != TYPE_DICTIONARY:
                    return _err("bad_loaded_item_entry", sk)
                var li: Dictionary = raw_li
                for lisk in ["item_id", "source_item_id", "lot_id", "owner", "pid"]:
                    if not _has_nonempty_str(li, lisk):
                        return _err("bad_loaded_item_str", lisk)
                for liik in ["qty", "size", "load_units", "sea_seq"]:
                    if not li.has(liik) or not _is_strict_int(li[liik]):
                        return _err("bad_loaded_item_int", liik)
                if not li.has("fee") or not _is_finite_nonneg(li["fee"]):
                    return _err("bad_loaded_item_fee", sk)
                var li_lid: String = String(li["lot_id"])
                if not lots_d.has(li_lid):
                    return _err("loaded_item_unknown_lot", li_lid)
                var li_lot: Dictionary = lots_d[li_lid]
                if String(li_lot["mode"]) != "sea" or String(li_lot["owner"]) != String(li["owner"]) \
                        or String(li_lot["pid"]) != String(li["pid"]) \
                        or String(li_lot["sea_port"]) != fp or String(li_lot["sea_dest"]) != tp:
                    return _err("loaded_item_lot_mismatch", li_lid)
                var li_sz: int = int(norm["products"][String(li["pid"])]["size"])
                if int(li["size"]) != li_sz or li_sz > cap_cfg or int(li["qty"]) <= 0:
                    return _err("loaded_item_size_or_qty_bad", li_lid)
                var li_load: int = _safe_mul_load(int(li["qty"]), li_sz)
                if li_load != int(li["load_units"]):
                    return _err("loaded_item_load_mismatch", li_lid)
                var li_fee: float = SeaPlanner.calc_sea_fee(li_load, sail_days, rate_cfg)
                if not is_finite(li_fee) or abs(float(li["fee"]) - li_fee) > EPS:
                    return _err("loaded_item_fee_tampered", li_lid)
                var li_seq: int = int(li["sea_seq"])
                if not deposit_sea_by_seq.has(li_seq):
                    return _err("loaded_item_missing_deposit_sea", str(li_seq))
                var dsi: Dictionary = deposit_sea_by_seq[li_seq]
                if String(dsi["lot_id"]) != li_lid or int(dsi["deposit_day"]) >= dep_day:
                    return _err("loaded_item_cutoff_or_lot_violation", li_lid)
                if li_seq < prev_seq:
                    return _err("loaded_item_seq_out_of_order", sk)
                prev_seq = li_seq
                calc_load += li_load
                calc_fee += li_fee
                var li_oid: String = String(li["owner"])
                owner_fee_sum[li_oid] = float(owner_fee_sum.get(li_oid, 0.0)) + li_fee
                lot_sea_freight[li_lid] = float(lot_sea_freight[li_lid]) + li_fee
                lot_q_map[li_lid] = int(lot_q_map.get(li_lid, 0)) + int(li["qty"])
            if calc_load != int(sail["load_units"]) or calc_load > cap_cfg:
                return _err("sailing_load_sum_mismatch", sk)
            if abs(calc_fee - float(sail["total_fee"])) > EPS:
                return _err("sailing_fee_sum_mismatch", sk)
            if owner_fee_sum.size() != s_charges.size():
                return _err("sailing_charge_owner_set_mismatch", sk)
            for raw_oid in s_charges.keys():
                if typeof(raw_oid) != TYPE_STRING or not owners_d.has(String(raw_oid)):
                    return _err("bad_sailing_charge_owner", sk)
                var coid: String = String(raw_oid)
                if not _is_finite_nonneg(s_charges[coid]) or not h_charges.has(coid):
                    return _err("sailing_charge_tampered", coid)
                var sfee: float = float(s_charges[coid])
                if abs(sfee - float(owner_fee_sum.get(coid, -1.0))) > EPS or abs(sfee - float(h_charges[coid])) > EPS:
                    return _err("sailing_charge_tampered", coid)
                sea_spent_by_owner[coid] = float(sea_spent_by_owner[coid]) + sfee
            sea_fee_total += calc_fee
            sail_live_load[sk] = 0
            sail_expected_lot_qty[sk] = lot_q_map
        if abs(sea_fee_total - sea_owner_cash) > EPS:
            return _err("sea_owner_cash_conservation")

    # Verify living items, available_day consistency (R2-1), branch uniqueness, counter bounds, and lot conservation
    var valid_item_states := ITEM_STATES
    if has_sea:
        valid_item_states = ITEM_STATES_SEA
    var sail_live_lot_qty := {}
    for sk in sail_live_load.keys():
        sail_live_lot_qty[sk] = {}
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
        if not valid_item_states.has(sname):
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

        var lot_mode := "land"
        if has_sea:
            lot_mode = String(lot["mode"])
            for si_k in ["sea_seq", "sea_deposit_day", "port_ready_day", "delivered_day"]:
                if not it.has(si_k) or not _is_strict_int(it[si_k]):
                    return _err("bad_item_sea_int_field", si_k)
            if not _has_str_field(it, "sea_sail_id"):
                return _err("bad_item_sea_sail_id", iid)

        var loc: String = String(it["location"])
        var it_seq: int = int(it["seq"])
        if sname == "owner_origin":
            if loc != String(lot["initial_location"]) or not String(it["post_id"]).is_empty() \
                    or not String(it["contract_id"]).is_empty() or not String(it["trip_id"]).is_empty() \
                    or item_to_contract.has(iid) or it_seq != 0 or it_avail != int(lot["available_day"]):
                return _err("bad_owner_origin_item", iid)
            if has_sea and (int(it["sea_seq"]) != 0 or not String(it["sea_sail_id"]).is_empty()):
                return _err("bad_owner_origin_sea_fields", iid)
        elif sname == "sea_wait" or sname == "sea_onboard" or sname == "sea_handling":
            if not has_sea or lot_mode != "sea":
                return _err("sea_state_on_land_lot", iid)
            var it_sseq: int = int(it["sea_seq"])
            var it_sdep: int = int(it["sea_deposit_day"])
            if it_sseq <= 0 or it_sseq >= sea_next_seq or not deposit_sea_by_seq.has(it_sseq):
                return _err("item_missing_deposit_sea_history", iid)
            var dsi: Dictionary = deposit_sea_by_seq[it_sseq]
            if String(dsi["lot_id"]) != lid or int(dsi["deposit_day"]) != it_sdep or int(dsi["available_day"]) != it_avail:
                return _err("item_deposit_sea_mismatch", iid)
            if not String(it["post_id"]).is_empty() or not String(it["contract_id"]).is_empty() or not String(it["trip_id"]).is_empty() or item_to_contract.has(iid):
                return _err("sea_item_has_land_refs", iid)
            var p_sz: int = int(norm["products"][String(lot["pid"])]["size"])
            if p_sz > int(sea_cfg["capacity"]):
                return _err("sea_item_exceeds_capacity", iid)
            if sname == "sea_wait":
                if loc != String(lot["sea_port"]) or not String(it["sea_sail_id"]).is_empty() or it_seq != 0:
                    return _err("bad_sea_wait_item", iid)
            elif sname == "sea_onboard":
                var sk_on: String = String(it["sea_sail_id"])
                if not sailings_d.has(sk_on) or loc != sk_on:
                    return _err("bad_sea_onboard_item", iid)
                var s_on: Dictionary = sailings_d[sk_on]
                if String(s_on["state"]) != "sailing" or String(s_on["from_port"]) != String(lot["sea_port"]) or String(s_on["to_port"]) != String(lot["sea_dest"]):
                    return _err("bad_sea_onboard_sailing", iid)
                sail_live_load[sk_on] = int(sail_live_load[sk_on]) + int(it["qty"]) * p_sz
                sail_live_lot_qty[sk_on][lid] = int(sail_live_lot_qty[sk_on].get(lid, 0)) + int(it["qty"])
            elif sname == "sea_handling":
                var sk_h: String = String(it["sea_sail_id"])
                if not sailings_d.has(sk_h) or loc != String(lot["sea_dest"]):
                    return _err("bad_sea_handling_item", iid)
                var s_h: Dictionary = sailings_d[sk_h]
                if String(s_h["state"]) != "handling" or String(s_h["to_port"]) != String(lot["sea_dest"]):
                    return _err("bad_sea_handling_sailing", iid)
                sail_live_load[sk_h] = int(sail_live_load[sk_h]) + int(it["qty"]) * p_sz
                sail_live_lot_qty[sk_h][lid] = int(sail_live_lot_qty[sk_h].get(lid, 0)) + int(it["qty"])
        elif sname == "delivered" and has_sea and lot_mode == "sea" and String(lot["destination"]) == String(lot["sea_dest"]):
            var sk_del: String = String(it["sea_sail_id"])
            if loc != String(lot["sea_dest"]) or not String(it["carrier_id"]).is_empty() \
                    or not String(it["contract_id"]).is_empty() or not String(it["trip_id"]).is_empty() \
                    or not String(it["post_id"]).is_empty() or item_to_contract.has(iid) or it_seq != 0:
                return _err("bad_sea_delivered_item", iid)
            if not sailings_d.has(sk_del):
                return _err("orphan_sea_delivered_sailing", iid)
            var s_del: Dictionary = sailings_d[sk_del]
            if String(s_del["state"]) != "completed" or String(s_del["to_port"]) != String(lot["sea_dest"]):
                return _err("sea_delivered_sailing_mismatch", iid)
            if int(it["delivered_day"]) < int(s_del["release_day"]) or int(it["delivered_day"]) > cur_day:
                return _err("sea_delivered_day_invalid", iid)
        else:
            if it_seq <= 0 or not deposit_avail_by_seq.has(it_seq):
                return _err("item_missing_deposit_history", iid)
            var dep_info: Dictionary = deposit_avail_by_seq[it_seq]
            if String(dep_info["lot_id"]) != lid or int(dep_info["available_day"]) != it_avail:
                return _err("item_available_day_deposit_mismatch", iid)
            if has_sea and lot_mode == "sea":
                var sk_rel: String = String(it["sea_sail_id"])
                if String(lot["destination"]) == String(lot["sea_dest"]):
                    return _err("sea_direct_lot_in_land_state", iid)
                if sk_rel.is_empty() or not sailings_d.has(sk_rel) or String(dep_info["sea_sail_id"]) != sk_rel:
                    return _err("sea_land_item_missing_sailing", iid)
                var s_rel: Dictionary = sailings_d[sk_rel]
                if String(s_rel["state"]) != "completed" or int(s_rel["release_day"]) != it_avail \
                        or int(it["port_ready_day"]) != int(s_rel["release_day"]):
                    return _err("sea_land_item_release_mismatch", iid)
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

    if has_sea:
        for sk in sailings_d.keys():
            var sail: Dictionary = sailings_d[sk]
            if String(sail["state"]) == "sailing" or String(sail["state"]) == "handling":
                if int(sail_live_load[sk]) != int(sail["load_units"]):
                    return _err("sailing_live_load_mismatch", String(sk))
                if sail_live_lot_qty[sk] != sail_expected_lot_qty[sk]:
                    return _err("sailing_live_lot_qty_mismatch", String(sk))

    for lid in lots_d.keys():
        var lot: Dictionary = lots_d[lid]
        if int(lot_qty_sum[lid]) != int(lot["initial_qty"]):
            return _err("lot_qty_conservation", lid)
        if abs(float(lot_cost_sum[lid]) - float(lot["initial_cost_total"])) > EPS:
            return _err("lot_cost_conservation", lid)
        var exp_fr_delta: float = float(lot_freight_delivered[lid]) + float(lot_sea_freight[lid])
        if abs((float(lot_freight_sum[lid]) - float(lot["initial_paid_freight"])) - exp_fr_delta) > EPS:
            return _err("lot_freight_conservation", lid)

    var cur_cash := 0.0
    for oid in owners_d.keys():
        var oc: float = float(owners_d[oid])
        cur_cash += oc
        var exp_oc: float = float(owner_init[oid]) - float(owner_spent[oid]) - float(sea_spent_by_owner[oid])
        if abs(oc - exp_oc) > EPS:
            return _err("owner_cash_conservation", oid)
        if has_sea and abs(oc - float(replay_owner_cash[oid])) > EPS:
            return _err("owner_cash_replay_mismatch", oid)
    for cid in carriers_d.keys():
        var cc: float = float(carriers_d[cid]["cash"])
        cur_cash += cc
        if abs(cc - (float(carrier_init[cid]) + float(carrier_earned[cid]))) > EPS:
            return _err("carrier_cash_conservation", cid)
    if abs((cur_cash + escrow_sum + sea_fee_total) - init_cash) > EPS:
        return _err("cash_conservation")

    return _ok()


func export_snapshot() -> Dictionary:
    if not _configured:
        return _err("not_initialized")
    var sver := SCHEMA_VERSION
    if _initial_config.has("sea"):
        sver = SCHEMA_VERSION_SEA
    var snap := {
        "schema": SCHEMA,
        "schema_version": sver,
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
    var ext_chk := _validate_and_normalize_config(external_initial_def)
    if not ext_chk["ok"]:
        return _err("invalid_external_initial_def", String(ext_chk.get("reason", "")))
    var ext_norm: Dictionary = ext_chk["config"]
    var expected_ver := SCHEMA_VERSION
    if ext_norm.has("sea"):
        expected_ver = SCHEMA_VERSION_SEA
    if not _is_strict_int(snap["schema_version"]) or int(snap["schema_version"]) != expected_ver:
        return _err("unsupported_schema_version")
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

