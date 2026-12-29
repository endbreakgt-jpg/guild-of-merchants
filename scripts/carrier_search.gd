extends RefCounted

const MODES := ["off","overlap_v1","range_v1","combined_v1"]
const RANGE_MODES := ["range_v1","combined_v1"]
const WAIT_DAYS := 7

var waits := {}
var intents := {}

func reset() -> void:
    waits.clear()
    intents.clear()

func snapshot() -> Dictionary:
    return {"waits":waits.duplicate(true),"intents":intents.duplicate(true)}

func restore(state: Dictionary) -> void:
    waits = state.waits.duplicate(true)
    intents = state.intents.duplicate(true)

static func limit(mode: String) -> int:
    return 2 if mode in ["overlap_v1","combined_v1"] else 1

static func intent_position(npc: Dictionary, intent: Dictionary, days: int, day: int) -> bool:
    var leg: Dictionary = npc.get("carrier_job",{})
    if npc.enroute:
        return npc.city == intent.source and npc.dest == intent.via and leg.get("movement_kind") == "empty" \
            and leg.get("departure_day") == intent.first_day and leg.get("days") == days \
            and npc.arrival_day == intent.first_day + days
    return npc.city == intent.via and leg.is_empty() and day >= intent.first_day + days

func active_intent(w, npc: Dictionary, intent: Dictionary) -> bool:
    return not intent.is_empty() and w._cargo_used(npc) == 0 and w._relay_recovery.assignment(w,npc).is_empty() \
        and w._carrier_route_allowed(npc,intent.source,intent.via) \
        and w._carrier_route_allowed(npc,intent.via,intent.target) \
        and intent_position(npc,intent,maxi(1,w._route_days(intent.source,intent.via)),w.day)

func occupancy(w, npc: Dictionary, city: String, include_intents: bool) -> Dictionary:
    var result := {"count":0,"incoming_empty":0,"intended":0,"waiting":0,"incoming_loaded":0}
    for other in w.traders:
        if other.id == npc.id:
            continue
        var empty: bool = other.enroute and other.dest == city and other.get("carrier_job",{}).get("movement_kind") == "empty"
        var intent: Dictionary = intents.get(other.id,{})
        var intended: bool = include_intents and intent.get("target") == city and active_intent(w,other,intent)
        result.count += int(empty or intended)
        result.incoming_empty += int(empty)
        result.intended += int(intended)
        result.waiting += int(not other.enroute and other.city == city and other.role == "logistics")
        result.incoming_loaded += int(other.enroute and other.dest == city and other.get("carrier_job",{}).get("movement_kind") == "mixed")
    return result

func clear_intent(w, npc: Dictionary, reason: String) -> void:
    if not intents.has(npc.id):
        return
    var intent: Dictionary = intents[npc.id]
    intents.erase(npc.id)
    if w._trace.active:
        w._trace.row("carrier_search_intents",[w.day,npc.id,"clear",reason,intent.source,intent.via,intent.target,intent.first_day])

func before_turn(w, npc: Dictionary) -> void:
    if intents.has(npc.id) and not active_intent(w,npc,intents[npc.id]):
        clear_intent(w,npc,"route_or_assignment")

func after_turn(w, npc: Dictionary) -> void:
    if waits.get(npc.id,{}).get("last_day") != w.day:
        waits.erase(npc.id)
    if not intents.has(npc.id):
        return
    var intent: Dictionary = intents[npc.id]
    if npc.enroute and npc.get("carrier_job",{}).get("departure_day") == w.day and intent.first_day != w.day:
        clear_intent(w,npc,npc.carrier_job.get("movement_kind",""))
    elif not active_intent(w,npc,intent):
        clear_intent(w,npc,"route_or_assignment")

func next_wait(npc: Dictionary, day: int) -> int:
    var row: Dictionary = waits.get(npc.id,{})
    var previous: int = row.get("last_day",-1)
    if previous == day:
        return row.days
    return row.days + 1 if previous == day - 1 and not row.is_empty() else 1

func quote(w, npc: Dictionary, via: String, target: String, incoming: Dictionary) -> Dictionary:
    var first := maxi(1,w._route_days(npc.city,via))
    var eta := first
    var cost: float = w._calc_edge_travel_cost(npc.city,via,0).total
    if via != target:
        eta += maxi(1,w._route_days(via,target)) + 1
        cost += w._calc_edge_travel_cost(via,target,0).total
    var offer: Dictionary = w._best_commission(npc,target,incoming,eta,cost,int(via != target))
    if offer.is_empty():
        return {}
    var reward := 0.0
    var slots := 0
    var units := 0
    for job in offer.jobs:
        reward += job.reward
        slots += job.quantity * maxi(1,int(w.products[job.product_id].size))
        units += job.quantity
    return {"via":via,"target":target,"first":first,"eta":eta,"score":offer.score,
        "empty_cost":cost,"loaded_cost":w._calc_edge_travel_cost(target,offer.destination_city,slots).total,
        "reward":reward,"units":units,"delivery":offer.destination_city,"quoted_jobs":offer.jobs}

static func better(candidate: Dictionary, best: Dictionary) -> bool:
    if best.is_empty() or candidate.score != best.score:
        return best.is_empty() or candidate.score > best.score
    if candidate.eta != best.eta:
        return candidate.eta < best.eta
    if candidate.empty_cost != best.empty_cost:
        return candidate.empty_cost < best.empty_cost
    if candidate.via != best.via:
        return candidate.via < best.via
    return candidate.target < best.target

func blocked(w, npc: Dictionary, city: String, stage: String, include_intents: bool) -> bool:
    var observation := occupancy(w,npc,city,include_intents)
    if observation.count < limit(w.carrier_search_mode):
        return false
    if w._has_land_transport():
        w._land.event("search_block", {"actor": npc.id, "city": npc.city, "dst": city, "stage": stage, "occupancy": observation})
    if w._trace.active:
        w._trace.row("carrier_search_blocks",[w.day,npc.id,npc.city,stage,city,observation.count,
            observation.incoming_empty,observation.intended,observation.waiting,observation.incoming_loaded])
    return true

func search(w, npc: Dictionary, incoming: Dictionary) -> void:
    if npc.enroute or npc.has("carrier_job") or not w._relay_recovery.assignment(w,npc).is_empty():
        clear_intent(w,npc,"existing_work")
        return
    var range_enabled: bool = w.carrier_search_mode in RANGE_MODES
    var old_intent: Dictionary = intents.get(npc.id,{})
    var waited := next_wait(npc,w.day) if range_enabled else 0
    var best := {}
    var local_count := 0
    var remote_count := 0
    for via in w.adj.get(npc.city,[]):
        if not w._carrier_route_allowed(npc,npc.city,via) or blocked(w,npc,via,"adjacent",range_enabled):
            continue
        var candidate := quote(w,npc,via,via,incoming)
        if not candidate.is_empty():
            local_count += 1
            if candidate.score > best.get("score",-1.0):
                best = candidate
    if best.is_empty() and range_enabled and waited >= WAIT_DAYS and old_intent.is_empty():
        for via in w.adj.get(npc.city,[]):
            if not w._carrier_route_allowed(npc,npc.city,via) or blocked(w,npc,via,"first",false):
                continue
            for target in w.adj.get(via,[]):
                if target == npc.city or target in w.adj.get(npc.city,[]) or not w._carrier_route_allowed(npc,via,target):
                    continue
                if blocked(w,npc,target,"target",true):
                    continue
                var candidate := quote(w,npc,via,target,incoming)
                if not candidate.is_empty():
                    remote_count += 1
                    if better(candidate,best):
                        best = candidate
    var departed := false
    if not best.is_empty():
        var remote: bool = best.via != best.target
        if not blocked(w,npc,best.via,"recheck_first",range_enabled and not remote) \
                and (not remote or not blocked(w,npc,best.target,"recheck_target",true)):
            departed = w._depart_empty_carrier(npc,{"movement_kind":"empty","source_city":npc.city,
                "destination_city":best.via,"days":best.first,"score":best.score})
        if departed:
            waits.erase(npc.id)
            clear_intent(w,npc,"continue" if old_intent.get("target") == best.via else "different_route")
            if remote:
                intents[npc.id] = {"source":npc.city,"via":best.via,"target":best.target,"first_day":w.day}
                if w._trace.active:
                    w._trace.row("carrier_search_intents",[w.day,npc.id,"create","first_departure",npc.city,best.via,best.target,w.day])
    if not departed:
        clear_intent(w,npc,"no_candidate" if best.is_empty() else "departure_failed")
        if range_enabled:
            waits[npc.id] = {"days":waited,"last_day":w.day}
    if w._trace.active:
        var order_ids := PackedStringArray()
        for job in best.get("quoted_jobs",[]):
            order_ids.append(str(job.origin_order_id))
        w._trace.row("carrier_search",[w.day,npc.id,npc.city,waited,local_count,remote_count,
            best.get("via",""),best.get("target",""),best.get("delivery",""),best.get("eta",0),
            best.get("score",0),best.get("units",0),best.get("reward",0),best.get("empty_cost",0),
            best.get("loaded_cost",0),"depart" if departed else ("wait" if best.is_empty() else "departure_failed"),
            " ".join(order_ids)])

static func saved_route(master, npc: Dictionary, source: String, target: String) -> bool:
    var province: String = npc.get("home_province","") if npc.get("province_lock",false) else ""
    return master.route_days.get(source,{}).has(target) \
        and (province.is_empty() or master.city_provinces.get(target) == province)

static func valid_state(state: Variant, mode: String, actors: Dictionary, recovery: Dictionary,
        master, day: int, check) -> bool:
    if not state is Dictionary or state.size() != 2 or not state.get("waits") is Dictionary or not state.get("intents") is Dictionary:
        return false
    if mode not in RANGE_MODES:
        return state.waits.is_empty() and state.intents.is_empty()
    for table in [state.waits,state.intents]:
        for npc_id in table:
            var npc: Dictionary = actors.get(npc_id,{})
            if npc.get("role") != "logistics" or recovery.has(npc_id) or not table[npc_id] is Dictionary:
                return false
            for qty in npc.cargo.values():
                if qty != 0:
                    return false
    for npc_id in state.waits:
        var row: Dictionary = state.waits[npc_id]
        var npc: Dictionary = actors[npc_id]
        if row.size() != 2 or not check.integer(row.get("days"),1) or not check.integer(row.get("last_day"),0) \
                or row.last_day != day or row.days > day + 1 or npc.enroute or npc.has("carrier_job") or state.intents.has(npc_id):
            return false
    for npc_id in state.intents:
        var intent: Dictionary = state.intents[npc_id]
        var npc: Dictionary = actors[npc_id]
        if intent.size() != 4 or not check.integer(intent.get("first_day"),0) or intent.first_day > day:
            return false
        for key in ["source","via","target"]:
            if not intent.get(key) is String or not master.city_provinces.has(intent[key]):
                return false
        if intent.source == intent.via or intent.source == intent.target or intent.via == intent.target \
                or master.route_days.get(intent.source,{}).has(intent.target) \
                or not saved_route(master,npc,intent.source,intent.via) or not saved_route(master,npc,intent.via,intent.target):
            return false
        if not intent_position(npc,intent,maxi(1,master.route_days[intent.source][intent.via]),day):
            return false
    return true
