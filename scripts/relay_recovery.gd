extends RefCounted

const Finance = preload("res://scripts/finance_system.gd")
const MAX_EXPECTED_WAIT := 7
const REMOTE_AGE := 7
const URGENT_AGE := 14
const STALL_DAYS := 7

# A route table depends on the origin and direction-specific regional rules,
# not on an NPC's inventory or on the job being considered.
var _routes := {}
var _day := -1
var _attempts := {}

func begin_day(w) -> void:
    if _day != w.day:
        _day = w.day
        _routes.clear()
        _attempts.clear()

func paths(w, npc: Dictionary, origin: String) -> Dictionary:
    begin_day(w)
    var province: String = npc.get("home_province","") if npc.get("province_lock",false) else ""
    var key := [province,origin]
    if _routes.has(key):
        return _routes[key]
    var found := {}
    var open: Array = [[0,"",origin,0]]
    while not open.is_empty():
        open.sort()
        var route: Array = open.pop_front()
        var city: String = route[2]
        if found.has(city):
            continue
        found[city] = {"days":route[0],"next":route[1],"hops":route[3]}
        for neighbor in w.adj.get(city,[]):
            if not found.has(neighbor) and w._carrier_route_allowed(npc,city,neighbor):
                open.append([route[0]+int(w._master.route_days[city][neighbor]),
                    neighbor if city == origin else route[1],neighbor,route[3]+1])
    _routes[key] = found
    return found

func approaches(w, first: Dictionary, hub: String, final_city: String, first_days: int) -> Array:
    var result := []
    for npc in w.traders:
        if not _qualifies(w,npc,first.id,hub,final_city,1) or not assignment(w,npc).is_empty():
            continue
        var origin: String = npc.city
        var remaining := 0
        var movement: Dictionary = npc.get("carrier_job",{})
        if npc.enroute:
            # An overdue delivery or a first-leg unload can be held by
            # settlement. Their release time is unknown.
            if npc.arrival_day <= w.day or movement.is_empty():
                continue
            if movement.movement_kind != "empty" and (movement.movement_kind != "mixed"
                    or (movement.has("hub") and npc.dest == movement.hub)):
                continue
            origin = npc.dest
            remaining = npc.arrival_day - w.day
            if movement.movement_kind == "empty" and w._cargo_used(npc) != 0:
                continue
            if not w.logistics_depart_same_day or (movement.movement_kind == "empty" and origin != hub):
                remaining += 1
        elif not movement.is_empty() or w._cargo_used(npc) != 0:
            continue
        var path: Dictionary = paths(w,npc,origin).get(hub,{})
        if path.is_empty() or (origin != hub and not w.logistics_allow_empty_move):
            continue
        var eta: int = remaining + path.days + maxi(0,path.hops-1)
        var wait := maxi(0,eta-first_days)
        if wait <= MAX_EXPECTED_WAIT:
            result.append({"capacity":npc.cap,"eta":eta,"wait":wait,"npc":npc.id})
    return result

func _qualifies(w, npc: Dictionary, first: String, hub: String, final_city: String, capacity: int) -> bool:
    return npc.get("role") == "logistics" and npc.id != first and npc.cap >= capacity \
        and w._carrier_route_allowed(npc,hub,final_city)

func assignment(w, npc: Dictionary) -> Dictionary:
    for entry in w._warehouse.book.entries.values():
        if entry.get("recovery",{}).get("npc") == npc.id:
            return entry
    return {}

func _log(w, entry: Dictionary, phase: String, npc: String, detail: String) -> void:
    if w._has_land_transport():
        w._land.event("recovery", {"action": phase, "actor": npc, "job_id": entry.relay_job_id, "city": entry.city, "reason": detail})
    if w._trace.active:
        w._trace.row("relay_recovery",[w.day,entry.relay_job_id,entry.city,npc,phase,detail,w.day-entry.day])

func clear(w, entry: Dictionary, reason: String) -> void:
    if entry.has("recovery"):
        _log(w,entry,"release",entry.recovery.npc,reason)
        entry.erase("recovery")

func clear_all(w) -> void:
    for entry in w._warehouse.book.entries.values():
        clear(w,entry,"mode_change")

func arrive(w, npc: Dictionary) -> void:
    var entry := assignment(w,npc)
    if not entry.is_empty():
        entry.recovery.progress_day = w.day
        _log(w,entry,"arrive",npc.id,npc.city)

func _ready_for_job(w, npc: Dictionary, entry: Dictionary) -> bool:
    return _qualifies(w,npc,entry.job.first_carrier,entry.city,entry.job.destination_city,entry.job.capacity_used)

func prune(w) -> void:
    begin_day(w)
    for entry in w._warehouse.book.entries.values():
        if not entry.has("recovery"):
            continue
        var npc: Dictionary = w._warehouse.actor(w,["npc",entry.recovery.npc,""])
        if npc.is_empty() or not _ready_for_job(w,npc,entry) or not w.logistics_allow_empty_move:
            clear(w,entry,"ineligible")
        elif not npc.enroute and w.day - int(entry.recovery.progress_day) >= STALL_DAYS:
            clear(w,entry,"no_progress")

func _failure(w, entry: Dictionary, npc: Dictionary, reason: String) -> void:
    begin_day(w)
    var job_id: int = entry.relay_job_id
    if not _attempts.has(job_id):
        _attempts[job_id] = {}
    _attempts[job_id][npc.id] = reason
    _log(w,entry,"attempt_failed",npc.id,reason)

func pickup(w, npc: Dictionary) -> bool:
    for entry in w.RelayTransport.waiting(w,npc,false):
        if w.warehouse_handoff(entry.payer,Finance.actor(npc),entry.id):
            return true
        var reason := "settlement_failed"
        if entry.unpaid > 0 or w._warehouse.rejection == "unpaid_storage":
            reason = "storage_arrears"
        _failure(w,entry,npc,reason)
        if entry.get("recovery",{}).get("npc") == npc.id:
            clear(w,entry,reason)
    return false

func send(w, npc: Dictionary, occupied: Dictionary, urgent: bool, attached_only: bool) -> bool:
    var options := []
    var assigned := assignment(w,npc)
    for entry in w._warehouse.book.entries.values():
        if entry.kind != "relay" or not entry.has("relay_job_id") or entry.city == npc.city:
            continue
        if not assigned.is_empty() and entry != assigned:
            continue
        if attached_only and entry != assigned:
            continue
        if entry.has("recovery") and entry.recovery.npc != npc.id:
            continue
        var age: int = w.day - entry.day
        if not attached_only and (age >= URGENT_AGE) != urgent:
            continue
        if not _ready_for_job(w,npc,entry) or _attempts.get(entry.relay_job_id,{}).has(npc.id):
            if entry == assigned:
                clear(w,entry,"ineligible")
            continue
        if entry.unpaid > 0:
            if entry == assigned:
                clear(w,entry,"storage_arrears")
            continue
        var route: Dictionary = paths(w,npc,npc.city).get(entry.city,{})
        if route.is_empty() or (age < REMOTE_AGE and entry.city not in w.adj.get(npc.city,[])):
            if entry == assigned:
                clear(w,entry,"route_blocked")
            continue
        if age < REMOTE_AGE:
            route = {"days":w._route_days(npc.city,entry.city),"next":entry.city}
        options.append({"entry":entry,"route":route,"rank":[-age,route.days,entry.relay_job_id]})
    options.sort_custom(func(a,b): return a.rank < b.rank)
    for option in options:
        var entry: Dictionary = option.entry
        var destination: String = option.route.next
        if not w._carrier_route_allowed(npc,npc.city,destination):
            _failure(w,entry,npc,"route_blocked")
            clear(w,entry,"route_blocked")
            continue
        if occupied.has(destination):
            _failure(w,entry,npc,"occupied")
            clear(w,entry,"occupied")
            continue
        var move := {"movement_kind":"empty","source_city":npc.city,"destination_city":destination,
            "days":w._route_days(npc.city,destination),"score":1}
        if not w._depart_empty_carrier(npc,move):
            var reason := "travel_funds" if not is_finite(float(npc.cash)) or npc.cash < 0 else "settlement_failed"
            _failure(w,entry,npc,reason)
            clear(w,entry,reason)
            continue
        if not entry.has("recovery"):
            entry.recovery = {"npc":npc.id,"assigned_day":w.day,"progress_day":w.day}
            _log(w,entry,"assign",npc.id,entry.city)
        entry.recovery.progress_day = w.day
        _log(w,entry,"depart",npc.id,destination)
        return true
    return false

func direct_selected(w, npc: Dictionary) -> void:
    for entry in w._warehouse.book.entries.values():
        if entry.kind == "relay" and entry.has("relay_job_id") and w.day-entry.day < URGENT_AGE \
                and not entry.has("recovery") and _ready_for_job(w,npc,entry):
            var route: Dictionary = paths(w,npc,npc.city).get(entry.city,{})
            if not route.is_empty() and (w.day-entry.day >= REMOTE_AGE or entry.city in w.adj.get(npc.city,[])):
                _failure(w,entry,npc,"direct_priority")

func reason(w, entry: Dictionary) -> String:
    # Conditions at close: arrears and actual attempts take precedence,
    # then active assignments, then increasingly broad roster limitations.
    if entry.unpaid > 0:
        return "storage_arrears"
    var trials: Array = _attempts.get(entry.relay_job_id,{}).values()
    for key in ["settlement_failed","travel_funds"]:
        if key in trials:
            return key
    if entry.has("recovery"):
        return "repositioning"
    for key in ["occupied","direct_priority"]:
        if key in trials:
            return key
    var has_carrier := false
    var has_capacity := false
    var has_route := false
    var has_free := false
    var has_near := false
    for npc in w.traders:
        if npc.role != "logistics" or npc.id == entry.job.first_carrier:
            continue
        has_carrier = true
        if npc.cap < entry.job.capacity_used:
            continue
        has_capacity = true
        var city: String = npc.dest if npc.enroute else npc.city
        var route: Dictionary = paths(w,npc,city).get(entry.city,{})
        if not _ready_for_job(w,npc,entry) or route.is_empty():
            continue
        has_route = true
        if npc.enroute or w._cargo_used(npc) != 0 or not assignment(w,npc).is_empty():
            continue
        has_free = true
        if city == entry.city or entry.city in w.adj.get(city,[]):
            has_near = true
    if not has_carrier:
        return "no_eligible_carrier"
    if not has_capacity:
        return "capacity_insufficient"
    if not has_route:
        return "route_blocked"
    if not has_free:
        return "carrier_busy"
    if not w.logistics_allow_empty_move:
        return "no_empty_move"
    if not has_near and w.day-entry.day < REMOTE_AGE:
        return "carrier_distant"
    return "unknown"
