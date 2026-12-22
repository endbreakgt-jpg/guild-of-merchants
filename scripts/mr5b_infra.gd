extends "res://scripts/mr5bb_background.gd"

# One reservation per indivisible unit; sibling units share the contract id.
# Only outstanding units persist past an update.
const Plan = preload("res://scripts/mr5b_infra_plan.gd")
const QueueRule = preload("res://scripts/mr5b_infra_queue.gd")
var queue_mode := "i2"
var daily_factor := 1
var preserve := false
var planner := Plan.new()
var ages := {}
var measured := true


func coefficient() -> String:
    return "infra8"


func configure(w: World, factor := 1) -> bool:
    measured = not OS.get_cmdline_user_args().has("--infra-no-metrics")
    if factor != 1 or goods_filter.is_empty() or not super.configure(w,factor):
        return false
    queue_mode = QueueRule.mode(OS.get_cmdline_user_args(),"infra8")
    daily_factor = QueueRule.multiplier(queue_mode)
    preserve = queue_mode in ["i4","i5"]
    if queue_mode == "invalid" or not QueueRule.valid(roads,goods_filter,daily_factor):
        return false
    planner.refresh(roads,closed_edges)
    return true


func _valid_unit(j: Dictionary, day: int) -> bool:
    if not j.has_all(["quantity","contract","job_id","src","dest","size","pid","ask","fee","bid",
            "goods","reserved_goods","payer","purpose","buy","sell","path","index","elapsed","freight",
            "eta","state","entered","edge_eta","departure_day","buy_id","sell_id"]):
        return false
    if j.quantity != 1 or j.contract > j.job_id or j.contract < 1 or j.src == j.dest \
            or j.size != goods_filter.get(j.pid,0) or j.ask <= 0 or j.ask+j.fee > j.bid \
            or not is_finite(j.ask+j.bid+j.fee) or j.goods != j.ask or j.reserved_goods != j.goods \
            or j.payer != Demand.account(j.dest,j.purpose) or j.buy != Book.key(j.dest,j.purpose,j.pid,"buy") \
            or j.sell != Book.key(j.src,"free",j.pid,"sell"):
        return false
    var p: Dictionary = j.path
    if p.days <= 0 or p.cities.front() != j.src or p.cities.back() != j.dest \
            or p.edges.size()+1 != p.cities.size() or p.lengths.size()!=p.edges.size() \
            or j.index < 0 or j.index >= p.edges.size() or j.fee != 0.05*j.size*sqrt(p.days):
        return false
    var elapsed := 0
    var total := 0
    for i in p.edges.size():
        var r: Dictionary = roads.get(p.edges[i],{})
        if r.is_empty() or p.lengths[i]<=0 or not p.cities[i] in [r.a,r.b] or not p.cities[i+1] in [r.a,r.b] \
                or p.cities[i]==p.cities[i+1]:
            return false
        total += p.lengths[i]
        if i<j.index:
            elapsed += p.lengths[i]
    if total!=p.days or elapsed!=j.elapsed or not is_finite(j.freight) \
            or absf(j.freight-j.fee*(total-elapsed)/total)>1e-9 or j.eta<day:
        return false
    if j.state=="waiting":
        return j.index>0 and j.has("wait_since") and j.wait_since<=day and j.eta>=day+total-elapsed
    return j.state=="transit" and j.edge_eta>=day and j.edge_eta==j.entered+p.lengths[j.index] \
        and j.eta==j.entered+total-elapsed


func escrow(m, receipts: Dictionary, seen: Dictionary) -> float:
    var sum := 0.0
    for key in cargo:
        var j: Dictionary = cargo[key]
        if seen.has(key) or not _valid_unit(j,m.w.day) or key!=str(j.job_id) or j.job_id>=m.core._purpose_book.next_reservation \
                or j.departure_day>last_day or receipts.get(key,{})!=Dispatch.receipt(j):
            return NAN
        seen[key] = true
        sum += j.goods+j.freight
    return sum


# An empty set is valid. Null means the delivery ledger is inconsistent.
func _supplied(m) -> Variant:
    var reset := {}
    for j in arrival.get("jobs",[]):
        reset[j.buy] = true
    for event in m.dispatch.arrivals:
        for j in event.trip.jobs:
            reset[j.buy] = true
    for e in m.npc_events:
        if e.get("side")=="buy":
            reset[e.key] = true
    for e in m.log_rows:
        if e.get("day")==m.w.day and e.get("side")=="buy":
            reset[e.key] = true
    for i in range(m.relay._events.size()-1,-1,-1):
        var e: Dictionary = m.relay._events[i]
        if e.day < m.w.day:
            break
        if e.day==m.w.day and e.event=="deliver":
            if not e.get("id") is int:
                return null
            var parent = m.relay._parents.get(e.id)
            if not parent is Dictionary or parent.get("job_id") != e.id or not parent.has("buy"):
                return null
            reset[parent.buy] = true
    return reset


static func waiting_first(a: Dictionary,b: Dictionary) -> bool:
    if a.wait_since!=b.wait_since:
        return a.wait_since<b.wait_since
    if a.contract!=b.contract:
        return a.contract<b.contract
    return a.job_id<b.job_id


static func enter(j: Dictionary,day: int) -> void:
    j.state = "transit"
    j["entered"] = day
    j["edge_eta"] = day+j.path.lengths[j.index]
    j.eta = day+j.path.days-j.elapsed


func resume_waiting(pending: Dictionary, event: Dictionary) -> Dictionary:
    var held := {}
    var queue := []
    for j in pending.values():
        if j.state=="waiting":
            queue.append(j)
    queue.sort_custom(waiting_first)
    for j in queue:
        var id: String = j.path.edges[j.index]
        var cost: int = 8*j.size
        if id in closed_edges or held.has(id) or event.ticks.get(id,0)<cost:
            if preserve and not id in closed_edges and event.day-j.wait_since >= QueueRule.WAIT:
                held[id] = true
            j.eta = event.day+1+j.path.days-j.elapsed
            event.delayed[str(j.job_id)] = j.eta
            continue
        event.ticks[id] -= cost
        enter(j,event.day)
        event.resumed.append(j.job_id)
    return held


static func pocket(id: int, freight: bool) -> Array:
    var key := str(id)
    if freight:
        key = "fee_"+key
    return ["escrow","mr5bb:"+key,"goods"]


static func issue(orders: Array, seq: int, event: Dictionary, pending: Dictionary, legs: Array) -> bool:
    for o in orders:
        var first := seq
        for i in o.quantity:
            if seq>=Demand.MAX_DAY or pending.has(str(seq)) or event.day+o.path.days>=Demand.MAX_DAY:
                return false
            var j: Dictionary = o.duplicate()
            j.quantity = 1
            j.merge({"contract":first,"job_id":seq,"goods":o.ask,"reserved_goods":0.0,"freight":0.0,
                "state":"transit","departure_day":event.day,"index":0,"elapsed":0,"eta":0})
            enter(j,event.day)
            pending[str(seq)] = j
            event.jobs.append(j)
            legs.append(Finance.leg(j.payer,pocket(seq,false),j.goods,"infra_goods"))
            legs.append(Finance.leg(j.payer,pocket(seq,true),j.fee,"infra_freight"))
            seq += 1
    return true


static func unload(pending: Dictionary, event: Dictionary, legs: Array) -> void:
    for j in pending.values():
        if j.state!="transit" or j.edge_eta!=event.day:
            continue
        var p: Dictionary = j.path
        var k: int = j.index
        j.elapsed += p.lengths[k]
        j.index += 1
        var amount: float = j.fee*j.elapsed/p.days-(j.fee-j.freight)
        if j.index==p.edges.size():
            amount = j.freight
        var half := amount/2.0
        var source := pocket(j.job_id,true)
        legs.append(Finance.leg(source,Finance.private_account(p.cities[k]),half,"infra_from"))
        legs.append(Finance.leg(source,Finance.private_account(p.cities[k+1]),amount-half,"infra_to"))
        event.edges.append([j.job_id,p.edges[k],p.cities[k],p.cities[k+1],half,amount-half])
        if j.index==p.edges.size():
            legs.append(Finance.leg(pocket(j.job_id,false),Finance.private_account(j.src),j.goods,"infra_goods"))
            j.state = "delivered"
            event.jobs.append(j)
        else:
            j.state = "waiting"
            j["wait_since"] = event.day


# The existing settlement engine binds staged background goods accounts by string.
# Separate namespace for freight; no new global wallet or save field.
func _prepare(m, event: Dictionary, pending: Dictionary, legs: Array, delivery: bool, fault: String, reference: bool) -> Dictionary:
    var bindings := pending.duplicate()
    for key in pending:
        bindings["fee_"+key] = {"reserved_goods":pending[key].freight}
    var cash := Finance._prepare_settlement(m.w,legs,{"background":bindings},false,false,true)
    if not cash.ok or fault=="finance":
        return {}
    var next := {}
    if not event.jobs.is_empty():
        var j: Dictionary = event.jobs[0]
        var batch := {"src":j.src,"dest":j.dest,"background":true,"jobs":event.jobs}
        next = m.dispatch._market(m,batch,delivery,fault,reference)
        if next.is_empty():
            return {}
        if not delivery:
            for item in event.jobs:
                var row: Dictionary = next.purpose.rows[item.src][item.pid]
                var held: float = next.external.protection[item.src].get(item.pid,row.protected)
                if row.free-row.handoff < held-1e-8:
                    return {"conflict":true}
    if not fault.is_empty():
        return {}
    var book: Dictionary = next.get("book",m.core._purpose_book)
    if not event.delayed.is_empty():
        if next.is_empty():
            book = book.duplicate(true)
        for key in event.delayed:
            book.reservations[key].eta = event.delayed[key]
    # Apply staged pocket writes only. City balances remain untouched until commit.
    var writes := []
    for entry in cash.writes:
        if entry[1]=="reserved_goods":
            entry[0][entry[1]] = entry[2]
        else:
            writes.append(entry)
    for key in pending:
        var unit: Dictionary = pending[key]
        unit.freight = bindings["fee_"+key].reserved_goods
        if unit.state=="delivered":
            if unit.reserved_goods!=0 or absf(unit.freight)>1e-9 or book.reservations.has(key):
                return {}
        elif not _valid_unit(unit,event.day) or book.reservations.get(key,{})!=Dispatch.receipt(unit):
            return {}
    return {"next":next,"writes":writes,"book":book}


func _commit(m, result: Dictionary, pending: Dictionary, event: Dictionary) -> void:
    var core = m.core
    var next: Dictionary = result.next
    if not next.is_empty():
        for field in ["changes","scans","days"]:
            event[field] = next[field]
        for pair in next.register:
            core._markets[pair[0]][pair[1]] = core._market_fields(pair[0],pair[1])
            core._registered_since.get_or_add(pair[0],{})[pair[1]] = event.day
        m.w.stock = next.stock
        m.w.price = next.price
        core._purpose = next.purpose
        core._regional_offers = next.offers
        core._external = next.external
        m.deferred = next.deferred
        m.closed = next.closed
    core._purpose_book = result.book
    if not result.writes.is_empty():
        m._settle(result.writes)
    for j in event.jobs:
        if j.state=="delivered":
            pending.erase(str(j.job_id))
    cargo = pending
    if not event.jobs.is_empty() or not event.edges.is_empty() or not event.delayed.is_empty() or not event.resumed.is_empty():
        m.serial += 1


func process(m, delivery: bool, fault := "", reference := false) -> bool:
    var w: World = m.w
    var day := w.day
    if not m.stopped.is_empty() or not m.valid_funds(w._market_trial_funds()) \
            or not m.core._validate_market(w.stock,w.price,w._market_trial_funds()).ok:
        return false
    if day!=last_day+1 or (delivery and arrival.get("day")==day) or (not delivery and day!=119 and arrival.get("day")!=day):
        return false
    var start := Time.get_ticks_usec()
    var event := {"day":day,"jobs":[],"edges":[],"resumed":[],"delayed":{},"changes":{},"scans":0,"days":0}
    var pending := cargo.duplicate(true)
    var legs := []
    var next_ages := ages
    var next_plan := planner
    if delivery:
        unload(pending,event,legs)
    else:
        var current := {}
        for r in w.routes:
            if r.days<=0 or current.has(r.route_id):
                return false
            current[r.route_id] = {"a":r.from,"b":r.to,"days":r.days,"rank2":w.cities[r.from].rank+w.cities[r.to].rank}
        if current!=roads or closed_edges!=planner.unavailable:
            next_plan = Plan.new()
            next_plan.rebuilds = planner.rebuilds
            next_plan.refresh(current,closed_edges)
        event["ticks"] = Plan.charge(ticks,current,closed_edges,daily_factor)
        var held := resume_waiting(pending,event)
        var supplied = _supplied(m)
        if supplied == null:
            return false
        var selected := next_plan.plan(m,goods_filter,event.ticks,ages,supplied,held)
        if selected.is_empty():
            return false
        next_ages = selected.ages
        event["candidates"] = selected.candidates
        event["skipped"] = selected.skipped
        event["rebuilds"] = next_plan.rebuilds
        if not issue(selected.orders,m.core._purpose_book.next_reservation,event,pending,legs):
            return false
    var result := _prepare(m,event,pending,legs,delivery,fault,reference)
    if result.is_empty() or result.has("conflict"):
        return false
    _commit(m,result,pending,event)
    if measured:
        event["usec"] = Time.get_ticks_usec()-start
    if delivery:
        arrival = event
    else:
        planner = next_plan
        roads = planner.network
        ages = next_ages
        ticks = event.ticks
        last_day = day
        shipment = event
    return true
