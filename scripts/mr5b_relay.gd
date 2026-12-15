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
    if m.relay != self or not m.ready() or not m.active_id.is_empty() or not m.valid_funds(m.w._market_trial_funds()):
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
        if not m.areas.has(actor) or a.is_empty() or a.city != path[start] or a.enroute or units > a.cap \
                or not assignment(actor).is_empty() or m.dispatch.last_move.get(actor) == m.w.day:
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
    var ask: float = offers[request.sell].price
    var bid: float = offers[request.buy].price
    var rate: float = _depots[hub].rate
    var price := terms(request.origin,request.quantity,size,ask,bid,days,rate)
    if not price.ok:
        return _reject("margin")
    var payer: Array = b.payer if request.origin == "buy" else s.payer
    var buyer_due: float = price.goods + (price.costs if payer == b.payer else 0.0)
    if F.available(m.w,b.payer) < buyer_due or F.available(m.w,payer) < price.costs:
        return _reject("budget")
    var eta: int = m.w.day + days[0] + days[1]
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
    _parents[p.job_id] = p
    _seals[p.job_id] = hash(p)
    m.serial += 1
    _events.append({"day":m.w.day,"serial":m.serial,"id":p.job_id,"event":event,"actor":id,
        "index":p.index,"eta":p.eta,"state":p.state,"legs":legs.duplicate(true),"scans":next.get("scans",0)})
    error = ""
    return true


func accept(m, offer: Dictionary, fault := "") -> bool:
    if not offer.get("ok",false) or not offer.get("request") is Dictionary:
        return false
    var p := quote(m,offer.request)
    if not p.ok or p != offer:
        error = p.get("reason","stale")
        return false
    var legs := []
    for key in POCKETS:
        legs.append(F.leg(p.payer if key == "goods" else p.cost_payer,_ref(p,key),p.price[key],"relay_hold"))
    _travel(m,p,p.edges[0],legs)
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
            if a.city != city or a.enroute != moving or a.dest != (p.edges[p.index].dest if moving else "") \
                    or a.arrival_day != (p.until if moving else 0) or (moving and p.until < m.w.day):
                return NAN
        for pocket in POCKETS:
            var value: float = p.cash[pocket]
            if not is_finite(value) or value < 0 or (p.state == "delivered" and value > 1e-8):
                return NAN
            total += value
    return total
