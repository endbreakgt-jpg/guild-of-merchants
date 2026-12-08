extends RefCounted

const Finance = preload("res://scripts/finance_system.gd")
const Mixed = preload("res://scripts/mixed_transport.gd")
const EMPTY := {"next_id":1,"entries":{}}
var book := EMPTY.duplicate(true)
var definitions := {}
var rejection := ""

func _reject(reason: String) -> bool:
    rejection = reason
    return false

static func master(rows: Array, cities: Dictionary) -> Dictionary:
    var result := {}
    for row in rows:
        var city: String = row.get("city_id","")
        var capacity: String = str(row.get("capacity",""))
        var rate: String = str(row.get("rate",""))
        if not cities.has(city) or result.has(city) or not capacity.is_valid_int() or not rate.is_valid_float():
            return {"ok":false}
        var cap := capacity.to_int()
        var cost := rate.to_float()
        if cap < 0 or cap >= 9007199254740992 or not is_finite(cost) or cost < 0:
            return {"ok":false}
        result[city] = {"capacity":cap,"rate":cost}
    return {"ok":true,"definitions":result}

func used(city: String) -> int:
    var total := 0
    for entry in book.entries.values():
        if entry.city == city and entry.kind != "reservation":
            total += entry.qty * entry.size
    return total

func reserved(city: String) -> int:
    var total := 0
    for entry in book.entries.values():
        if entry.city == city and entry.kind == "reservation":
            total += entry.qty * entry.size
    return total

func escrow_binding(ref: Array, staged: Dictionary) -> Array:
    if ref[2] == "storage":
        var entry: Dictionary = staged.get("storage", {})
        if entry.is_empty() or "warehouse:" + str(entry.id) != ref[1]:
            entry = book.entries.get(ref[1].trim_prefix("warehouse:"), {})
        if not entry.is_empty() and Finance.storage_escrow(entry) == ref:
            return [entry,"held"]
    elif ref[2] in ["goods","reward"] and ref[1].begins_with("job:"):
        for entry in book.entries.values():
            if entry.kind == "relay" and Finance.commercial_escrow({},entry.job,ref[2]) == ref:
                return [entry.job,"reserved_goods" if ref[2] == "goods" else "reserved_reward"]
    return []

func balances(into: Dictionary) -> void:
    for e in book.entries.values():
        into[Finance.storage_escrow(e)] = e.held
        if e.kind == "relay":
            into[Finance.commercial_escrow({},e.job,"goods")] = e.job.reserved_goods
            into[Finance.commercial_escrow({},e.job,"reward")] = e.job.reserved_reward

static func actor(w, owner: Array) -> Dictionary:
    if owner == Finance.actor(w.player,true):
        return w.player
    for npc in w.traders:
        if owner == Finance.actor(npc):
            return npc
    return {}

func _location(a: Dictionary, city: String) -> bool:
    return not a.is_empty() and a.get("city") == city and not a.get("enroute",false) and not a.has("carrier_job")

func _entry(w, city: String, pid: String, qty: int, payer: Array, days: int) -> Dictionary:
    var cfg: Dictionary = definitions.get(city,{})
    if cfg.get("capacity",0) <= 0 or not w.products.has(pid) or qty <= 0 or days <= 0:
        _reject("no_facility_or_invalid_request")
        return {}
    if days >= 9007199254740992 - w.day or book.next_id >= 9007199254740991:
        return {}
    var size := maxi(1,w.products[pid].size)
    if qty > floori(float(cfg.capacity - used(city) - reserved(city)) / size):
        _reject("warehouse_capacity")
        return {}
    var prepay: float = float(qty * size) * days * cfg.rate
    if not is_finite(prepay) or (prepay > 0 and Finance.available(w,payer) < prepay):
        _reject("prepayment_funds")
        return {}
    return {"id":book.next_id,"city":city,"pid":pid,"qty":qty,"size":size,"payer":payer.duplicate(),
        "day":w.day,"last_day":w.day,"initial_qty":qty,"days":days,"until":w.day+days,"rate":cfg.rate,
        "held":0.0,"prepaid":prepay,"paid":0.0,"unpaid":0.0,"charged":0.0,"lots":[]}

func _reserve(w, entry: Dictionary) -> bool:
    var legs := [Finance.leg(entry.payer,Finance.storage_escrow(entry),entry.prepaid,"warehouse_prepay")]
    return w._real_settle(legs,_context(entry),{"storage":entry})

func _install(w, entry: Dictionary) -> int:
    book.entries[str(entry.id)] = entry
    book.next_id += 1
    _event(w,entry,"reserve" if entry.kind == "reservation" else "deposit",entry.qty)
    return entry.id

func deposit(w, owner: Array, city: String, pid: String, qty: int, days: int) -> int:
    rejection = "mode_or_permission"
    if w.warehouse_mode != "basic_v1":
        return 0
    var a := actor(w,owner)
    if not _location(a,city) or qty <= 0 or qty > a.cargo.get(pid,0):
        _reject("location_or_quantity")
        return 0
    var player_owner: bool = owner == Finance.actor(w.player,true)
    if player_owner and w.debug_test_inventory_active:
        _reject("test_inventory")
        return 0
    var entry := _entry(w,city,pid,qty,owner,days)
    if entry.is_empty():
        return 0
    var kept: Array = []
    if w._is_perishable(pid):
        if not player_owner or not w.cargo_lots.has(pid) or w._lots_total(pid) != a.cargo[pid]:
            _reject("freshness_unavailable")
            return 0
        var remaining := qty
        for lot in w.cargo_lots[pid]:
            var take := mini(lot.qty,remaining)
            if take > 0:
                entry.lots.append({"qty":take,"age":lot.age})
            if take < lot.qty:
                kept.append({"qty":lot.qty-take,"age":lot.age})
            remaining -= take
        if remaining != 0:
            return 0
    entry.merge({"kind":"self","owner":owner.duplicate(),"depositor":owner.duplicate()})
    if not _reserve(w,entry):
        _reject("account_or_settlement")
        return 0
    a.cargo[pid] -= qty
    if not entry.lots.is_empty():
        w.cargo_lots[pid] = kept
    return _install(w,entry)

func withdraw(w, owner: Array, id: int) -> bool:
    var e: Dictionary = book.entries.get(str(id),{})
    if e.get("kind") != "self" or e.owner != owner:
        return _reject("owner_or_entry")
    var a := actor(w,owner)
    if (owner[0] == "player" and w.debug_test_inventory_active) or not _location(a,e.city) or (e.qty > 0 and w._cargo_used(a) + e.qty * e.size > a.cap):
        return _reject("location_inventory_or_capacity")
    if not _close(w,e):
        return false
    if e.qty > 0:
        a.cargo[e.pid] = a.cargo.get(e.pid,0) + e.qty
        if not e.lots.is_empty():
            var lots: Array = w.cargo_lots.get(e.pid,[])
            lots.append_array(e.lots)
            lots.sort_custom(func(x: Dictionary,y: Dictionary) -> bool: return x.age > y.age)
            w.cargo_lots[e.pid] = lots
    book.entries.erase(str(id))
    _event(w,e,"withdraw",e.qty)
    return true

# Intercept only an actually established mixed shipment at its dispatch city,
# before the first travel day. Reattachment resumes that same authorized leg.
func park(w, carrier: Array, id: int, days: int) -> int:
    rejection = "custody_or_cargo"
    var npc := actor(w,carrier)
    var movement: Dictionary = npc.get("carrier_job",{})
    if w.warehouse_mode != "basic_v1" or carrier.size() != 3 or carrier[0] != "npc" or movement.get("departure_day") != w.day:
        return 0
    if not Mixed.valid_movement(npc,movement,w.stock,w.products,w._save):
        return 0
    for job in movement.jobs:
        if job.job_id != id or job.get("relayed",false) or job.has("hub"):
            continue
        if w._is_perishable(job.product_id) and float(w.product_decay_cfg.get(job.product_id,{}).get("rate",w.player_decay_default_rate)) > 0:
            return 0
        var entry := _entry(w,npc.city,job.product_id,job.quantity,job.reward_payer,days)
        if entry.is_empty():
            return 0
        entry.merge({"kind":"relay","owner":Finance.private_account(job.source_city),
            "depositor":carrier.duplicate(),"job":job,"travel_cost":movement.travel_cost.duplicate(true)})
        if not _reserve(w,entry):
            return 0
        movement.jobs.erase(job)
        movement.capacity_used -= job.capacity_used
        npc.cargo[job.product_id] = 0
        if movement.jobs.is_empty():
            npc.enroute = false
            npc.dest = ""
            npc.erase("carrier_job")
        return _install(w,entry)
    return 0

func handoff(w, authorizer: Array, receiver: Array, id: int) -> bool:
    var e: Dictionary = book.entries.get(str(id),{})
    rejection = "custody_or_route"
    if e.get("kind") != "relay" or authorizer != e.payer or receiver.size() != 3 or receiver[0] != "npc":
        return false
    var npc := actor(w,receiver)
    var job: Dictionary = e.job
    if not _location(npc,e.city) or npc.role != "logistics" or w._cargo_used(npc) != 0 or npc.cap < job.capacity_used:
        return false
    if not w._carrier_route_allowed(npc,e.city,job.destination_city):
        return false
    var days := maxi(1,w._route_days(e.city,job.destination_city))
    var travel := {"destination_city":job.destination_city,"source_city":e.city,"travel_cost":e.travel_cost}
    var legs := []
    if job.has("hub"):
        if receiver == e.depositor:
            return false
        if not w._prepare_carrier_travel(npc,travel,job.capacity_used,legs):
            return _reject("carrier_travel_funds")
    elif job.days != days:
        return false
    var cash_before: float = npc.cash
    if not _close(w,e,legs):
        return false
    var movement_id := "relay:%d:%d" % [job.job_id,w.day]
    job.days = days
    job.movement_id = movement_id
    job.departure_day = w.day
    job.arrival_day = w.day + job.days
    job["relayed"] = true
    var movement := {"movement_kind":"mixed","movement_id":movement_id,"npc_id":npc.id,
        "source_city":e.city,"destination_city":job.destination_city,"days":job.days,
        "capacity_used":job.capacity_used,"travel_cost":e.travel_cost,"jobs":[job]}
    if job.has("hub"):
        movement.hub = job.hub
        if travel.has("recirculation_travel"):
            movement.recirculation_travel = travel.recirculation_travel
    if w.relay_mode == "relay_v2":
        var previous: Dictionary = w._relay_recovery.assignment(w,npc)
        if not previous.is_empty() and previous != e:
            w._relay_recovery.clear(w,previous,"other_pickup")
        w._relay_recovery.clear(w,e,"picked_up")
    book.entries.erase(str(id))
    npc.cargo[job.product_id] = job.quantity
    w._start_carrier_leg(npc,movement)
    if job.has("hub"):
        w._record_carrier_travel(npc,movement,cash_before)
        if w._trace.active:
            w._trace.relay_custody(w, job, "pickup", npc.id, id)
            w._trace.row("relay_wait",[w.day,e.relay_job_id,e.city,"picked_up",0,w.day-e.day])
    _event(w,e,"handoff",e.qty,0.0,npc.id)
    if w._trace.active:
        w._trace.mixed_movement(w,npc,movement,"depart")
        w._trace.mixed_freight(w,npc,job,"resumed",[],null,false)
    return true

func _context(e: Dictionary) -> Array:
    return [e.city,e.pid,e.qty,Finance.storage_escrow(e)[1]]

func _event(w, e: Dictionary, event: String, qty: int, refund: float = 0.0, receiver: String = "") -> void:
    if w._has_land_transport():
        w._land.event("warehouse_" + event, {"storage_id": e.id, "city": e.city, "product": e.pid, "qty": qty,
            "job_id": e.get("relay_job_id"), "refund": refund, "receiver": receiver})
    if w._trace.active:
        w._trace.row("warehouse_events",[w.day,event,e.id,e.city,e.kind,e.pid,qty,e.size,
            e.owner[0],e.owner[1],e.payer[0],e.payer[1],e.get("job",{}).get("job_id",e.get("relay_job_id")),
            e.get("job",{}).get("destination_city",e.get("final_city")),e.until,e.prepaid,e.held,e.paid,e.unpaid,e.charged,refund,"daily" if w._day_in_progress else "between_days",e.depositor[1],receiver])

func _close(w, e: Dictionary, travel: Array = []) -> bool:
    if e.last_day < w.day:
        return _reject("daily_settlement_pending")
    var covered := minf(e.held,e.unpaid)
    var due: float = e.unpaid - covered
    if due > 0 and Finance.available(w,e.payer) < due:
        return _reject("unpaid_storage")
    var refund: float = e.held - covered
    var receiving := Finance.private_account(e.city)
    var escrow := Finance.storage_escrow(e)
    var legs := [Finance.leg(escrow,receiving,covered,"warehouse_daily_paid"),
        Finance.leg(e.payer,receiving,due,"warehouse_extend_paid"),
        Finance.leg(escrow,e.payer,refund,"warehouse_refund")]
    if not w._real_settle(legs + travel, [], {}, false, false):
        return _reject("warehouse_settlement_failed")
    if w._trace.active:
        var contexts := []
        for _leg in legs:
            contexts.append(_context(e))
        for _leg in travel:
            contexts.append([e.job.destination_city,"",0,"relay:%d:%d" % [e.job.job_id,w.day]])
        w._trace.finance.record(w,w._trace,legs + travel,[],[],contexts)
    e.paid += e.unpaid
    e.unpaid = 0.0
    _event(w,e,"closed",e.qty,refund)
    return true

func tick(w, relay_only: bool = false) -> void:
    for id in book.entries.keys():
        var e: Dictionary = book.entries[id]
        if e.kind == "reservation" or (relay_only and (e.kind != "relay" or not e.has("relay_job_id"))):
            continue
        while e.last_day < w.day:
            if not _day(w,e):
                break
            if e.qty == 0 and e.unpaid == 0:
                book.entries.erase(id)
                break

func _day(w, e: Dictionary) -> bool:
    var fee: float = e.qty * e.size * e.rate
    var due: float = e.unpaid + fee
    var covered := minf(e.held,due)
    var cash := minf(maxf(0.0,Finance.available(w,e.payer)),due-covered)
    var lots: Array = e.lots.duplicate(true)
    var remaining: int = e.qty
    if not lots.is_empty() and w.enable_player_decay:
        var cfg: Dictionary = w.product_decay_cfg.get(e.pid,{"rate":w.player_decay_default_rate,"grace":w.player_decay_grace_default})
        if float(cfg.rate) > 0:
            remaining = 0
            for lot in lots:
                lot.age += 1
                lot.qty = fresh_quantity(lot.qty,lot.age,cfg.rate,cfg.grace)
                remaining += lot.qty
            lots = lots.filter(func(lot): return lot.qty > 0)
    var refund: float = e.held - covered if remaining == 0 else 0.0
    var receiving := Finance.private_account(e.city)
    var escrow := Finance.storage_escrow(e)
    var legs := [Finance.leg(escrow,receiving,covered,"warehouse_daily_paid"),
        Finance.leg(e.payer,receiving,cash,"warehouse_extend_paid"),
        Finance.leg(escrow,e.payer,refund,"warehouse_refund")]
    if not w._real_settle(legs,_context(e)):
        return false
    e.last_day += 1
    e.paid += covered + cash
    e.charged += fee
    e.unpaid = maxf(0.0,due-covered-cash)
    var loss: int = e.qty-remaining
    e.qty = remaining
    e.lots = lots
    if loss > 0 and w._trace.active:
        w._trace.ledger.product(e.city,e.pid,"decay_loss",loss)
    _event(w,e,"daily",loss,refund)
    return true

static func fresh_quantity(qty: int, age: int, rate: float, grace: int) -> int:
    if age <= grace:
        return qty
    return int(maxf(0.0,floor(qty * (1.0-rate) + 0.0001)))

# The save validator combines these synthetic roster entries with live carriers
# to reject duplicate job IDs and validate the original order references.
static func parked_carrier(entry: Dictionary) -> Dictionary:
    var job: Dictionary = entry.job
    var id: String = entry.depositor[1]
    if job.has("hub"):
        job = job.duplicate()
        id = "warehouse"
        job.relayed = true
        job.days = entry.travel_cost.days
        job.departure_day = entry.day
        job.arrival_day = entry.day + job.days
        job.movement_id = "relay:%d:%d" % [job.job_id,entry.day]
    var movement := {"movement_kind":"mixed","npc_id":id,"movement_id":job.movement_id,
        "source_city":entry.city,"destination_city":job.destination_city,"departure_day":job.departure_day,
        "arrival_day":job.arrival_day,"days":job.days,"capacity_used":job.capacity_used,
        "jobs":[job],"travel_cost":entry.travel_cost}
    if job.has("hub"):
        movement.hub = job.hub
    return {"id":id,"city":entry.city,"dest":job.destination_city,"enroute":true,"arrival_day":job.arrival_day,
        "cap":job.capacity_used,"cargo":{entry.pid:entry.qty},"carrier_job":movement}

static func valid(book_value: Variant, mode: Variant, state: Dictionary, master, check, allow_unregistered: bool = false) -> bool:
    if mode not in ["off","basic_v1"] or not book_value is Dictionary:
        return false
    if not check.integer(book_value.get("next_id"),1) or not book_value.get("entries") is Dictionary:
        return false
    if mode == "off" and not book_value.entries.is_empty():
        return false
    var caps := {}
    var actors := {}
    actors[Finance.actor(state.player,true)] = true
    for npc in state.traders:
        actors[Finance.actor(npc)] = true
    for key in book_value.entries:
        var e: Variant = book_value.entries[key]
        if not e is Dictionary or not check.integer(e.get("id"),1) or str(int(e.id)) != key or e.id >= book_value.next_id:
            return false
        if not master.products.has(e.get("pid")) or not master.warehouses.has(e.get("city")):
            return false
        var limit: int = master.warehouses[e.city].capacity
        var size := maxi(1,master.products[e.pid].size)
        if limit <= 0 or e.get("size") != size or not check.integer(e.get("qty"),0):
            return false
        if not check.integer(e.get("initial_qty"),1) or e.qty > e.initial_qty:
            return false
        for field in ["day","last_day","until"]:
            if not check.integer(e.get(field),0):
                return false
        if not check.integer(e.get("days"),1) or e.until != e.day+e.days or e.last_day < e.day or e.last_day > state.day:
            return false
        for field in ["rate","held","prepaid","paid","unpaid","charged"]:
            if not check.number(e.get(field)) or e[field] < 0:
                return false
        if not is_equal_approx(e.prepaid,float(e.initial_qty)*size*e.days*e.rate):
            return false
        if not is_equal_approx(e.held,maxf(0.0,e.prepaid-e.paid)) or not is_equal_approx(e.charged,e.paid+e.unpaid) or (e.qty == 0 and (e.unpaid <= 0 or e.held > 0)):
            return false
        if e.charged > float(e.initial_qty)*size*(e.last_day-e.day)*e.rate + 0.000001:
            return false
        caps[e.city] = caps.get(e.city,0) + e.qty*size
        if caps[e.city] > limit or not e.get("lots") is Array:
            return false
        var lot_qty := 0
        for lot in e.lots:
            if not lot is Dictionary or not check.integer(lot.get("qty"),1) or not check.integer(lot.get("age"),0):
                return false
            lot_qty += int(lot.qty)
        if e.get("kind") == "reservation":
            if not check.integer(e.get("relay_job_id"),1) or not state.stock.has(e.get("final_city")) or e.has("job") or e.qty <= 0 or e.qty != e.initial_qty or not e.lots.is_empty():
                return false
            if e.last_day != e.day or e.days != 5 or e.paid != 0 or e.unpaid != 0 or not actors.has(e.get("depositor")):
                return false
        elif e.get("kind") == "self":
            if not actors.has(e.get("owner")) or e.get("payer") != e.owner or e.get("depositor") != e.owner or e.has("job"):
                return false
            if master.perishables.has(e.pid):
                if e.owner[0] != "player" or lot_qty != e.qty:
                    return false
            elif lot_qty != 0:
                return false
        elif e.get("kind") == "relay":
            if lot_qty != 0 or e.qty == 0 or not actors.has(e.get("depositor")) or e.depositor[0] != "npc" or master.perishables.get(e.pid,0.0) > 0:
                return false
            var job: Variant = e.get("job")
            if not job is Dictionary or not e.has("travel_cost"):
                return false
            for field in ["destination_city","movement_id","departure_day","arrival_day","days","capacity_used","source_city","reward_payer","product_id"]:
                if not job.has(field):
                    return false
            var source: String = e.city
            if e.has("relay_job_id"):
                if job.get("hub") != e.city or job.get("storage_id") != e.id or e.relay_job_id != job.get("job_id") or job.get("first_carrier") != e.depositor[1] or e.qty != job.get("quantity") or not check.integer(job.arrival_day,0) or job.arrival_day > e.day or not check.number(job.get("storage_fee")) or not is_equal_approx(e.prepaid,job.storage_fee):
                    return false
                source = job.source_city
            elif job.has("hub") or job.departure_day != e.day:
                return false
            if e.payer != job.reward_payer or e.owner != Finance.private_account(source) or job.product_id != e.pid:
                return false
            var parked := parked_carrier(e)
            if not Mixed.valid_movement(parked,parked.carrier_job, state.stock,master.products,check,allow_unregistered):
                return false
        else:
            return false
    return true
