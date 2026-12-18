extends RefCounted
## MR4 only. A parent owns the only physical lot and all four cash pockets.
const F = preload("res://scripts/finance_system.gd")
const Demand = preload("res://scripts/purpose_order_demand.gd")
const Dispatch = preload("res://scripts/mr5b_dispatch.gd")
const POCKETS = ["goods","first","second","storage"]
var _depots := {}
var _parents := {}
var _seals := {}
var _pending := {}
var _events := []
var error := ""


func configure(w: World) -> bool:
    if not _depots.is_empty():
        return false
    var reader := CsvLoader.new()
    var rows := reader.load_csv_dicts("res://data/warehouses.csv")
    reader.free()
    var master := preload("res://scripts/warehouse_system.gd").master(rows,w.cities)
    if not master.ok or master.definitions.is_empty() or master.definitions != w._warehouse.definitions:
        return false
    _depots = master.definitions
    return true


func snapshot() -> Dictionary:
    return _parents.duplicate(true)


func history() -> Array:
    return _events.duplicate(true)


func capacity(city: String) -> Dictionary:
    var limit: int = _depots.get(city,{}).get("capacity",0)
    var used := 0
    var reserved := 0
    for p in _parents.values():
        if p.hub == city:
            if p.slot == "reserved":
                reserved += p.load
            elif p.slot == "occupied":
                used += p.load
    return {"limit":limit,"used":used,"reserved":reserved,"free":limit-used-reserved}


func assignment(id: String) -> Dictionary:
    for p in _parents.values():
        for job in p.jobs:
            if job.actor == id and not job.done:
                return job.duplicate(true)
    return {}


func load_for(id: String) -> int:
    var job := assignment(id)
    if not job.is_empty():
        var p: Dictionary = _parents[job.parent]
        if p.holder == id:
            return p.load
    return 0


func _reject(reason: String) -> Dictionary:
    return {"ok":false,"reason":reason}


static func terms(origin: String, n: int, size: int, ask: float, bid: float, days: Array, rate: float) -> Dictionary:
    var goods := n * ask
    var first: float = 3.0 + 0.25*n*size*days[0]
    var second: float = 3.0 + 0.25*n*size*days[1]
    var storage := n*size*rate*5
    var costs := first + second + storage
    var ok := (origin == "buy" and goods + costs <= n*bid) or (origin == "sell" and goods <= n*bid and goods > costs)
    return {"ok":ok,"goods":goods,"first":first,"second":second,"storage":storage,"costs":costs}


func quote(m, request: Dictionary) -> Dictionary:
    return _quote(m,request,false,INF)


func _quote(m, request: Dictionary, automatic: bool, observed_bid: float) -> Dictionary:
    if m.relay != self or not m.ready() or not m.valid_funds(m.w._market_trial_funds()):
        return _reject("session")
    if automatic:
        if not m.auto_turn(request.get("first","")) or not m.auto_partner(request.get("second","")):
            return _reject("authority")
    elif m.auto_enabled or not m.active_id.is_empty():
        return _reject("session")
    for k in ["hub","first","second","buy","sell","origin"]:
        if not request.get(k) is String:
            return _reject("request")
    if not request.get("path") is Array or not request.get("quantity") is int or request.quantity <= 0:
        return _reject("quantity/path")
    var path: Array = request.path
    var hub: String = request.hub
    var cut := path.find(hub)
    if path.size() > 6 or cut <= 0 or cut >= path.size()-1 or not _depots.has(hub):
        return _reject("hub/path")
    for city in path:
        if not city is String or not m.w.cities.has(city) or path.count(city) != 1:
            return _reject("city")
    var src: String = path.front()
    var dest: String = path.back()
    if dest in m.w.adj[src] or request.first == request.second:
        return _reject("direct/duplicate")
    var book: Dictionary = m.core._purpose_book
    var offers: Dictionary = m.core._regional_offers
    for side in ["sell","buy"]:
        var key: String = request[side]
        var o: Dictionary = book.open.get(key,{})
        var offer: Dictionary = offers.get(key,{})
        if o.is_empty() or offer.is_empty() or o.side != side or o.updated != m.w.day or offer.day != m.w.day \
                or offer.order_id != o.id or o.open_qty != offer.quantity or request.quantity > o.open_qty:
            return _reject("order")
    var b: Dictionary = book.open[request.buy]
    var s: Dictionary = book.open[request.sell]
    var pid: String = b.pid
    if s.pid != pid or b.city != dest or s.city != src or s.purpose != "free" or not m.w.stock[src].has(pid) \
            or not m.core._purpose.eligible(dest,pid,b.purpose) or m.w.products[pid].decay_review != "-" \
            or b.payer != Demand.account(dest,b.purpose) or s.payer != F.private_account(src) \
            or request.quantity > m.w.get_market_external_stock(src,pid).get("purchase_limit",0):
        return _reject("stock/purpose")
    var size: int = m.w.products[pid].size
    var units: int = request.quantity * size
    if units <= 0 or units > capacity(hub).free:
        return _reject("capacity")
    var id: int = book.next_reservation
    var jobs := []
    var edges := []
    var days := []
    for index in 2:
        var actor: String = [request.first,request.second][index]
        var a: Dictionary = m._actor(actor)
        var start: int = [0,cut][index]
        var end: int = [cut,path.size()-1][index]
        if not m.areas.has(actor) or a.is_empty() or (a.city != path[start] and not (automatic and index == 1)) or a.enroute or units > a.cap \
                or not a.cargo.is_empty() or a.has("carrier_job") or not assignment(actor).is_empty() or m.dispatch.last_move.get(actor) == m.w.day:
            return _reject("actor")
        var travel := 0.0
        var duration := 0
        for i in range(start,end):
            var fare: Dictionary = m.route(path[i],path[i+1],units,actor)
            if fare.is_empty():
                return _reject("route")
            edges.append(fare)
            travel += fare.total
            duration += fare.days
        if a.cash < travel:
            return _reject("fare")
        days.append(duration)
        jobs.append({"parent":id,"id":"%d:%d" % [id,index],"actor":actor,"start":start,"end":end,
            "days":duration,"estimate":travel,"spent":0.0,"done":false})
    var extra := 0
    if automatic:
        var empty: Array = request.get("reposition",[])
        var rear: Dictionary = m._actor(request.second)
        if empty.is_empty() or empty.front() != rear.city or empty.back() != hub:
            return _reject("reposition")
        var empty_edges := []
        var empty_cost := 0.0
        for i in empty.size():
            if not empty[i] is String or empty.count(empty[i]) != 1:
                return _reject("reposition")
            if i+1 < empty.size():
                var fare: Dictionary = m.route(empty[i],empty[i+1],0,request.second)
                if fare.is_empty():
                    return _reject("reposition")
                empty_edges.append(fare)
                extra += fare.days
                empty_cost += fare.total
        if extra > days[0]+5:
            return _reject("reposition_late")
        if rear.cash < jobs[1].estimate+empty_cost:
            return _reject("fare")
        jobs[1].merge({"empty_path":empty.duplicate(),"empty_edges":empty_edges,"empty_index":0,
            "empty_days":extra,"empty_estimate":empty_cost,"empty_spent":0.0,"empty_state":"ready" if empty_edges.is_empty() else "stopped",
            "hub_eta":m.w.day+extra,"empty_until":0,"empty_wait_day":-1,"empty_wait":""})
    var ask: float = offers[request.sell].price
    var bid: float = offers[request.buy].price
    if automatic and m.profit_mode!="off":
        # A smaller lot must still fit the received unit price.
        bid = minf(bid, observed_bid)
    var rate: float = _depots[hub].rate
    var price := terms(request.origin,request.quantity,size,ask,bid,days,rate)
    if not price.ok:
        return _reject("margin")
    if automatic and m.profit_mode!="off":
        var travel_costs := [jobs[0].estimate,jobs[1].estimate+jobs[1].empty_estimate]
        price = preload("res://scripts/mr5b_profit_policy.gd").quote(m.profit_mode,request.origin,price,bid*request.quantity,travel_costs,days,extra)
        if not price.ok:
            return _reject(price.reason)
    var payer: Array = b.payer if request.origin == "buy" else s.payer
    var buyer_due: float = price.goods + (price.costs if payer == b.payer else 0.0)
    if F.available(m.w,b.payer) < buyer_due or F.available(m.w,payer) < price.costs:
        return _reject("budget")
    var eta: int = m.w.day + maxi(days[0],extra) + days[1]
    if eta >= Demand.MAX_DAY or id >= Demand.MAX_DAY:
        return _reject("overflow")
    return {"ok":true,"request":request.duplicate(true),"serial":m.serial,"session":m.get_instance_id(),
        "day":m.w.day,"job_id":id,"cargo_id":"lot:%d"%id,"warehouse_id":"slot:%d"%id,
        "src":src,"dest":dest,"hub":hub,"quantity":request.quantity,"pid":pid,"size":size,"load":units,
        "buy":request.buy,"sell":request.sell,"buy_id":b.id,"sell_id":s.id,"buy_day":b.issued,"sell_day":s.issued,
        "purpose":b.purpose,"ask":ask,"bid":bid,"price":price,"payer":b.payer.duplicate(),
        "cost_payer":payer.duplicate(),"extension_payer":payer.duplicate(),"rate":rate,"jobs":jobs,"edges":edges,
        "estimated":eta,"eta":eta,"index":0,"leg":0,"holder":request.first,"slot":"reserved",
        "charged":0,"extra_paid":0.0,"prepaid_used":0.0,"refund":0.0,"arrears":[],
        "cash":{"goods":0.0,"first":0.0,"second":0.0,"storage":0.0}}


func _ref(p: Dictionary, pocket: String) -> Array:
    return F.account("escrow","mr5b2a:%d"%p.job_id,pocket)


func binding(ref: Array, candidate: Dictionary) -> Array:
    if not _pending.is_empty() and is_same(candidate,_pending) and ref[2] in POCKETS and ref == _ref(candidate,ref[2]):
        return [candidate.cash,ref[2]]
    return []


func _travel(m, p: Dictionary, fare: Dictionary, legs: Array):
    var job: Dictionary = p.jobs[p.leg]
    var actor := F.actor(m._actor(job.actor))
    legs.append(F.leg(actor,F.private_account(fare.dest),fare.travel,"mr4_travel"))
    legs.append(F.leg(actor,F.public_account(fare.dest),fare.tax+fare.toll,"mr4_road"))
    job.spent += fare.total
    p["state"] = "moving"
    p["until"] = m.w.day + fare.days
    p["departed"] = m.w.day
    p.holder = job.actor


func _publish(m, p: Dictionary, event: String, legs: Array, next: Dictionary, fault: String) -> bool:
    if not is_same(m.relay,self) or not m.w._mr4_scene(m.w._mr4_owner) or m.w._mr4_owner.market != m:
        return false
    _pending = p
    var settlement := F._prepare_settlement(m.w,legs,{"mr5b2a":p},false,false,true)
    _pending = {}
    if not settlement.ok or not fault.is_empty():
        error = settlement.get("reason",fault)
        return false
    var core = m.core
    if not next.is_empty():
        for pid in next.get("register",[]):
            core._markets[p.dest][pid] = core._market_fields(p.dest,pid)
            core._registered_since.get_or_add(p.dest,{})[pid] = m.w.day
        if next.has("stock"):
            m.w.stock = next.stock
            m.w.price = next.price
        core._purpose = next.purpose
        core._purpose_book = next.book
        core._regional_offers = next.offers
        core._external = next.external
        m.deferred = next.deferred
        m.closed = next.closed
    m._settle(settlement.writes)
    var id: String = p.jobs[p.leg].actor
    var a: Dictionary = m._actor(id)
    if event in ["accept","depart","pickup"]:
        m._visit(id)
        a.enroute = true
        a.dest = p.edges[p.index].dest
        a.arrival_day = p.until
        m.dispatch.last_move[id] = m.w.day
    elif event in ["arrive","deposit","deliver"]:
        m._arrive(a)
    var second: Dictionary = p.jobs[1]
    if (event == "accept" and second.get("empty_state") == "moving") or event == "empty_depart":
        var rear: Dictionary = m._actor(second.actor)
        m._visit(second.actor)
        rear.enroute = true
        rear.dest = second.empty_edges[second.empty_index].dest
        rear.arrival_day = second.empty_until
        m.dispatch.last_move[second.actor] = m.w.day
    elif event == "empty_arrive":
        m._arrive(m._actor(second.actor))
    _parents[p.job_id] = p
    _seals[p.job_id] = hash(p)
    m.serial += 1
    _events.append({"day":m.w.day,"serial":m.serial,"id":p.job_id,"event":event,"actor":id,
        "index":p.index,"eta":p.eta,"state":p.state,"holder":p.holder,"slot":p.slot,
        "wait":p.get("wait",""),"cash":p.cash.duplicate(),"charged":p.charged,"arrears":p.arrears.duplicate(true),
        "receipt":core._purpose_book.reservations.get(str(p.job_id),{}).duplicate(),"legs":legs.duplicate(true),"scans":next.get("scans",0)})
    if second.has("empty_path"):
        var waiting := ""
        if event=="empty_wait" or (p.leg==0 and second.empty_state=="ready" and p.state!="stored"):
            waiting = second.actor
        elif event=="wait":
            waiting = second.actor if p.state=="stored" else id
        _events.back().merge({"cargo_actor":p.holder if p.state in ["moving","stopped"] else "",
            "leg_actor":id,"wait_actor":waiting,"extension_payer":p.extension_payer.duplicate(),
            "rear":second.actor,"rear_state":second.empty_state,
            "rear_index":second.empty_index,"rear_wait":second.empty_wait,"rear_eta":second.hub_eta,
            "rear_spent":second.empty_spent,"payer":p.cost_payer.duplicate(),
            "actor":second.actor if event.begins_with("empty_") else id},true)
    error = ""
    return true


func accept(m, offer: Dictionary, fault := "") -> bool:
    if not offer.get("ok",false) or not offer.get("request") is Dictionary:
        return false
    var p := quote(m,offer.request)
    if not p.ok or p != offer:
        error = p.get("reason","stale")
        return false
    return _accept_parent(m,p,fault)


func try_candidate(m, candidate: Dictionary, fault := "") -> Dictionary:
    if not is_same(candidate,m._auto_candidate) or m._auto_serial != m.serial or not m.auto_turn(m.active_id):
        return {"ok":false,"reason":"authority","fatal":true}
    var request: Dictionary = candidate.request.duplicate(true)
    var book: Dictionary = m.core._purpose_book.open
    var offers: Dictionary = m.core._regional_offers
    for side in ["buy","sell"]:
        var row: Dictionary = book.get(request[side],{})
        if row.get("id") != candidate[side+"_id"] or row.get("issued") != candidate[side+"_day"] or not offers.has(request[side]):
            return _reject("stale")
    if offers[request.sell].price != candidate.ask:
        return _reject("ask")
    if offers[request.buy].price < candidate.bid:
        return _reject("bid")
    var limit := mini(request.quantity,mini(book[request.buy].open_qty,book[request.sell].open_qty))
    var reason := "quantity"
    for n in range(limit,0,-1):
        request.quantity = n
        var p := _quote(m,request,true,candidate.bid)
        if not p.ok:
            reason = p.reason
            if reason in ["authority","session"]:
                return {"ok":false,"reason":reason,"fatal":true}
            continue
        p["observation"] = candidate.duplicate(true)
        if not _accept_parent(m,p,fault):
            return {"ok":false,"reason":"commit","fatal":true}
        return {"ok":true,"id":p.job_id,"quantity":n,"requested":candidate.request.quantity}
    return _reject(reason)


func _accept_parent(m,p: Dictionary,fault: String) -> bool:
    var legs := []
    for key in POCKETS:
        legs.append(F.leg(p.payer if key == "goods" else p.cost_payer,_ref(p,key),p.price[key],"relay_hold"))
    _travel(m,p,p.edges[0],legs)
    if p.jobs[1].get("empty_state") == "stopped":
        _empty_travel(m,p,legs)
    var next: Dictionary = m.dispatch._market(m,{"src":p.src,"dest":p.dest,"jobs":[p]},false,fault)
    if next.is_empty():
        error = "market"
        return false
    return _publish(m,p,"accept",legs,next,fault)


func escrow(m, receipts: Dictionary, seen: Dictionary) -> float:
    var total := 0.0
    var assigned := {}
    if _parents.size() != _seals.size():
        return NAN
    for id in _parents:
        var p: Dictionary = _parents[id]
        if hash(p) != _seals.get(id) or id != p.job_id or id >= m.core._purpose_book.next_reservation:
            return NAN
        var key := str(id)
        if p.state == "delivered":
            if receipts.has(key) or p.holder != "" or p.slot != "released":
                return NAN
        else:
            if seen.has(key) or receipts.get(key,{}) != Dispatch.receipt(p) or capacity(p.hub).free < 0:
                return NAN
            seen[key] = true
        for i in 2:
            var job: Dictionary = p.jobs[i]
            if job.done:
                continue
            var a: Dictionary = m._actor(job.actor)
            if a.is_empty() or assigned.has(a.id) or not a.cargo.is_empty() or a.has("carrier_job") or a.cap < p.load:
                return NAN
            assigned[a.id] = id
            var moving: bool = p.state == "moving" and i == p.leg
            var city: String = p.request.path[p.index] if i == p.leg else p.hub
            var dst: String = p.edges[p.index].dest if moving else ""
            var until: int = p.until if moving else 0
            if i == 1 and p.leg == 0 and job.has("empty_path"):
                city = job.empty_path[job.empty_index]
                moving = job.empty_state == "moving"
                dst = job.empty_edges[job.empty_index].dest if moving else ""
                until = job.empty_until if moving else 0
            if a.city != city or a.enroute != moving or a.dest != dst \
                    or a.arrival_day != until or (moving and until < m.w.day):
                return NAN
        for pocket in POCKETS:
            var value: float = p.cash[pocket]
            if not is_finite(value) or value < 0 or (p.state == "delivered" and value > 1e-8):
                return NAN
            total += value
    return total


func _arrival(m, p: Dictionary, fault: String) -> bool:
    if not _current(m,p):
        return false
    var job: Dictionary = p.jobs[p.leg]
    var a: Dictionary = m._actor(job.actor)
    if p.state != "moving" or p.until != m.w.day or a.arrival_day != p.until:
        return false
    p.index += 1
    p.state = "stopped"
    if p.index < job.end:
        return _publish(m,p,"arrive",[],{},fault)
    var pocket := "first" if p.leg == 0 else "second"
    var legs := [F.leg(_ref(p,pocket),F.actor(a),p.price[pocket],"relay_reward")]
    job.done = true
    if p.leg == 0:
        p.state = "stored"
        p.slot = "occupied"
        p.holder = p.warehouse_id
        p["deposited"] = m.w.day
        p["last_charge"] = m.w.day
        return _publish(m,p,"deposit",legs,{},fault)
    var next: Dictionary = m.dispatch._market(m,{"src":p.src,"dest":p.dest,"jobs":[p]},true,fault)
    if next.is_empty():
        return false
    legs.append(F.leg(_ref(p,"goods"),F.private_account(p.src),p.price.goods,"relay_goods"))
    p.state = "delivered"
    p.holder = ""
    p["delivered"] = m.w.day
    return _publish(m,p,"deliver",legs,next,fault)


# Charge completed nights only. Keep each unpaid vintage until actually funded.
func _rent(m, p: Dictionary, fault: String) -> bool:
    if not _current(m,p):
        return false
    if p.state != "stored" or p.last_charge + 1 != m.w.day:
        return false
    var was_unpaid: bool = not p.arrears.is_empty()
    var amount: float = p.load*p.rate
    var legs := []
    var depot := F.private_account(p.hub)
    if p.charged < 5:
        var debit: float = p.cash.storage if p.charged == 4 else amount
        legs.append(F.leg(_ref(p,"storage"),depot,debit,"relay_storage"))
        p.prepaid_used += debit
    else:
        p.arrears.append({"day":m.w.day,"due":amount})
        var available := F.available(m.w,p.extension_payer)
        if available < 0:
            return false
        while not p.arrears.is_empty():
            var debt: Dictionary = p.arrears[0]
            var paid := minf(available,debt.due)
            if paid > 0:
                legs.append(F.leg(p.extension_payer,depot,paid,"relay_extension"))
                available -= paid
                p.extra_paid += paid
                debt.due -= paid
            if debt.due > 0:
                break
            p.arrears.pop_front()
    p.charged += 1
    p.last_charge = m.w.day
    var next := {}
    # A rear arrival estimate is not a final delivery promise while rent is unpaid.
    # Reproject in the same candidate as rent; leave 2a control unchanged.
    # When the rear is ready, debt recovery is followed by _departure, which
    # checks the pickup/first loaded edge and publishes its actual ETA.
    if p.jobs[1].has("empty_path") and was_unpaid != (not p.arrears.is_empty()):
        if not p.arrears.is_empty() or p.jobs[1].empty_state != "ready":
            var eta = _forecast_auto(m,p)
            if p.eta != eta:
                next = _retime(m,p,eta)
                if next.is_empty():
                    return false
    return _publish(m,p,"rent",legs,next,fault)


func _retime(m, p: Dictionary, eta: Variant) -> Dictionary:
    var book: Dictionary = m.core._purpose_book.duplicate(true)
    var receipt: Dictionary = book.reservations[str(p.job_id)]
    if receipt != Dispatch.receipt(p):
        return {}
    p.eta = eta
    receipt.eta = eta
    var next := {"candidate_book":book,"purpose":m.core._purpose.fork()}
    if not m._replan(next,{"city":p.dest,"physical":[]}):
        return {}
    return next


func _departure(m, p: Dictionary, hold: bool, fault: String) -> bool:
    if not _current(m,p):
        return false
    if not p.state in ["stored","stopped"]:
        return false
    var pickup: bool = p.state == "stored"
    var index: int = 1 if pickup else p.leg
    var actor: String = p.jobs[index].actor
    var a: Dictionary = m._actor(actor)
    var path: Array = p.request.path
    if a.enroute or a.city != path[p.index] or m.dispatch.last_move.get(actor) == m.w.day:
        return false
    var fare: Dictionary = m.route(a.city,path[p.index+1],p.load,actor)
    var reason := ""
    if not p.arrears.is_empty():
        reason = "arrears"
    elif hold:
        reason = "controlled"
    elif fare.is_empty():
        reason = "route"
    elif a.cash < fare.total:
        reason = "fare"
    if not reason.is_empty():
        var update := {}
        if p.eta != null:
            update = _retime(m,p,null)
            if update.is_empty():
                return false
        p["wait"] = reason
        p["wait_day"] = m.w.day
        return _publish(m,p,"wait",[],update,fault)
    if fare != p.edges[p.index]:
        return false
    var eta: Variant = m.w.day
    for i in range(p.index,p.edges.size()):
        var driver: String = p.jobs[0 if i < p.jobs[0].end else 1].actor
        if m.route(path[i],path[i+1],p.load,driver).is_empty():
            eta = null
            break
        eta += p.edges[i].days
    if p.jobs[1].has("empty_path") and p.leg == 0 and not pickup:
        var hub_eta: Variant = p.jobs[1].hub_eta
        eta = null if eta == null or hub_eta == null else eta+maxi(0,hub_eta-(eta-p.jobs[1].days))
    var next := {}
    if p.eta != eta:
        next = _retime(m,p,eta)
        if next.is_empty():
            return false
    var legs := []
    if pickup:
        p.slot = "released"
        p.leg = 1
        p.refund = p.cash.storage
        if p.refund > 0:
            legs.append(F.leg(_ref(p,"storage"),p.cost_payer,p.refund,"relay_refund"))
    p.erase("wait")
    _travel(m,p,fare,legs)
    return _publish(m,p,"pickup" if pickup else "depart",legs,next,fault)


func process(m, holds: Array, fault := "") -> bool:
    if m.relay != self or not m.busy or m.plan_day != m.w.day or not m.valid_funds(m.w._market_trial_funds()):
        return false
    var ids := _parents.keys()
    ids.sort()
    for id in ids:
        var p: Dictionary = _parents[id]
        if p.jobs[1].has("empty_path"):
            if not _process_auto(m,id,holds,fault):
                return false
            continue
        if p.state == "delivered":
            continue
        if p.state == "moving":
            if p.until > m.w.day:
                continue
            if not _arrival(m,p.duplicate(true),fault):
                return false
        elif p.state == "stored":
            if not _rent(m,p.duplicate(true),fault):
                return false
        p = _parents[id]
        if p.state in ["stored","stopped"]:
            if p.get("wait_day") == m.w.day or not _departure(m,p.duplicate(true),id in holds,fault):
                return false
    return m.valid_funds(m.w._market_trial_funds())


func _current(m, candidate: Dictionary) -> bool:
    var id = candidate.get("job_id")
    return m.relay == self and _parents.has(id) and not is_same(_parents[id],candidate) \
        and candidate == _parents[id] and _seals[id] == hash(candidate) and m.valid_funds(m.w._market_trial_funds())


func _empty_travel(m,p: Dictionary,legs: Array) -> void:
    var job: Dictionary = p.jobs[1]
    var fare: Dictionary = job.empty_edges[job.empty_index]
    var actor := F.actor(m._actor(job.actor))
    legs.append(F.leg(actor,F.private_account(fare.dest),fare.travel,"relay_reposition"))
    legs.append(F.leg(actor,F.public_account(fare.dest),fare.tax+fare.toll,"relay_reposition_road"))
    job.empty_spent += fare.total
    job.empty_state = "moving"
    job.empty_until = m.w.day+fare.days
    job.empty_wait = ""


func _empty_arrival(m,p: Dictionary,fault: String) -> bool:
    if not _current(m,p):
        return false
    var job: Dictionary = p.jobs[1]
    if job.empty_state != "moving" or job.empty_until != m.w.day:
        return false
    job.empty_index += 1
    job.empty_until = 0
    job.empty_state = "ready" if job.empty_index == job.empty_edges.size() else "stopped"
    if job.empty_state == "ready":
        job.hub_eta = m.w.day
    return _publish(m,p,"empty_arrive",[],{},fault)


# Recompute against actual remaining edges. Already departed edges retain their arrival date.
func _forecast_auto(m,p: Dictionary) -> Variant:
    var rear: Dictionary = p.jobs[1]
    if not p.arrears.is_empty() or rear.hub_eta == null:
        return null
    var h: int = m.w.day
    if p.leg == 0:
        if p.state == "stored":
            h = m.w.day
        else:
            if p.get("wait_day") == m.w.day:
                return null
            var i: int = p.index
            if p.state == "moving":
                h = p.until
                i += 1
            for j in range(i,p.jobs[0].end):
                if m.route(p.request.path[j],p.request.path[j+1],p.load,p.jobs[0].actor).is_empty():
                    return null
                h += p.edges[j].days
        for j in range(p.jobs[1].start,p.edges.size()):
            if m.route(p.request.path[j],p.request.path[j+1],p.load,rear.actor).is_empty():
                return null
        return maxi(h,rear.hub_eta)+rear.days
    return p.eta


func _empty_departure(m,p: Dictionary,fault: String) -> bool:
    if not _current(m,p):
        return false
    var job: Dictionary = p.jobs[1]
    if job.empty_state != "stopped" or job.empty_wait_day == m.w.day:
        return false
    var a: Dictionary = m._actor(job.actor)
    if a.enroute or m.dispatch.last_move.get(job.actor) == m.w.day:
        return false
    var fare: Dictionary = m.route(a.city,job.empty_path[job.empty_index+1],0,job.actor)
    var legs := []
    var event := "empty_depart"
    if fare.is_empty() or a.cash < fare.total:
        job.empty_wait = "route" if fare.is_empty() else "fare"
        job.empty_wait_day = m.w.day
        job.hub_eta = null
        event = "empty_wait"
    else:
        if fare != job.empty_edges[job.empty_index]:
            return false
        var remaining := 0
        for i in range(job.empty_index,job.empty_edges.size()):
            if m.route(job.empty_path[i],job.empty_path[i+1],0,job.actor).is_empty():
                remaining = -1
                break
            remaining += job.empty_edges[i].days
        job.hub_eta = m.w.day+remaining if remaining >= 0 else null
        _empty_travel(m,p,legs)
    var eta = _forecast_auto(m,p)
    var next := {}
    if p.eta != eta:
        next = _retime(m,p,eta)
        if next.is_empty():
            return false
    return _publish(m,p,event,legs,next,fault)


func _process_auto(m,id: int,holds: Array,fault: String) -> bool:
    var p: Dictionary = _parents[id]
    if p.state == "delivered":
        return true
    if p.state == "stored" and not _rent(m,p.duplicate(true),fault):
        return false
    p = _parents[id]
    if p.state == "moving" and p.until == m.w.day and not _arrival(m,p.duplicate(true),fault):
        return false
    p = _parents[id]
    if p.state == "delivered":
        return true
    if p.jobs[1].empty_state == "moving" and p.jobs[1].empty_until == m.w.day:
        if not _empty_arrival(m,p.duplicate(true),fault):
            return false
    p = _parents[id]
    if p.jobs[1].empty_state == "stopped" and not _empty_departure(m,p.duplicate(true),fault):
        return false
    p = _parents[id]
    if p.state == "stored" and p.jobs[1].empty_state != "ready":
        # Cargo is physically in warehouse, independent of the rear actor.
        return true
    if p.state in ["stopped","stored"]:
        return _departure(m,p.duplicate(true),id in holds,fault)
    return true
