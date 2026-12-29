extends "res://scripts/mr5bb_background.gd"

# One reservation per indivisible unit; sibling units share the contract id.
# Only outstanding units persist past an update.
const Config = preload("res://scripts/mr5b_infra_config.gd")
const Plan = preload("res://scripts/mr5b_infra_plan.gd")
const QueueRule = preload("res://scripts/mr5b_infra_queue.gd")
var queue_mode := "i2"
var payment_mode := "arrival"
var dispatch_payment := false
var product_mode := false
var source_ids := {}
var origin_mode := false
var unit_ticks := 8
var daily_factor := 1
var preserve := false
var road_level_mode := "city_rank"
var road_levels := {}
var origin_ledger := {}
var planner := Plan.new()
var ages := {}
var measured := true


func coefficient() -> String:
    return "infra8"


func _build_roads(w: World) -> Dictionary:
    var out := {}
    for r in w.routes:
        if r.days <= 0 or out.has(r.route_id):
            return {}
        var r2 := 0
        if road_level_mode == Config.ROAD_LEVEL_10:
            if not road_levels.has(r.route_id):
                return {}
            var lv = road_levels[r.route_id]
            if not lv is int or lv < Config.ROAD_LEVEL_MIN or lv > Config.ROAD_LEVEL_MAX:
                return {}
            r2 = 2 * lv
        elif road_level_mode == Config.ROAD_LEVEL_DEFAULT:
            r2 = int(w.cities[r.from].rank) + int(w.cities[r.to].rank)
        else:
            return {}
        out[r.route_id] = {"a": r.from, "b": r.to, "days": r.days, "rank2": r2}
    return out


func configure(w: World, factor := 1) -> bool:
    var user_args := OS.get_cmdline_user_args()
    measured = not user_args.has("--infra-no-metrics")
    if factor != 1 or goods_filter.is_empty() or not super.configure(w,factor):
        return false
    queue_mode = QueueRule.mode(user_args,"infra8")
    payment_mode = QueueRule.payment_mode(user_args,"infra8",queue_mode)
    dispatch_payment = payment_mode == QueueRule.PAY_DISPATCH
    origin_mode = QueueRule.is_origin(queue_mode)
    unit_ticks = QueueRule.unit_ticks(queue_mode)
    daily_factor = QueueRule.multiplier(queue_mode)
    preserve = QueueRule.preserve_enabled(queue_mode)
    var capacity := Config.capacity_mode(user_args, road_level_mode)
    product_mode = capacity == "product"
    if capacity == "invalid" or (product_mode and goods_filter.keys() != Config.EXPECTED_18):
        return false
    if product_mode:
        for city in w.cities:
            source_ids[city] = true
    if queue_mode == "invalid" or payment_mode == "invalid":
        return false
    for arg in user_args:
        if arg == Config.ROAD_LEVEL_FLAG or arg.begins_with(Config.ROAD_LEVEL_FLAG + "="):
            if arg != Config.ROAD_LEVEL_FLAG + "=" + Config.ROAD_LEVEL_10 \
                    or road_level_mode != Config.ROAD_LEVEL_10 \
                    or queue_mode != "i7" or not dispatch_payment:
                return false
    if road_level_mode == Config.ROAD_LEVEL_10:
        if not origin_mode or queue_mode != "i7" or not dispatch_payment or daily_factor != 4:
            return false
        if road_levels.size() != w.routes.size():
            return false
        roads = _build_roads(w)
        if roads.is_empty():
            return false
    elif road_level_mode == Config.ROAD_LEVEL_DEFAULT:
        if not road_levels.is_empty():
            return false
    else:
        return false
    if not QueueRule.valid(roads,goods_filter,daily_factor,queue_mode):
        return false
    if origin_mode:
        origin_ledger = Plan.new_origin_ledger(product_mode)
    else:
        origin_ledger = {}
    planner.refresh(roads,closed_edges)
    return true


func _valid_product_ledger() -> bool:
    if not origin_ledger.has_all(["keys","roads"]):
        return false
    var recorded: Dictionary = shipment.get("origin_ticks", {})
    if recorded.size() != origin_ledger.keys.size():
        return false
    for key in origin_ledger.keys:
        if not key is String:
            return false
        var parts := Plan.split_key(key, true)
        if parts.is_empty() or not roads.has(parts[0]) or not origin_ledger.roads.has(parts[0]) \
                or not source_ids.has(parts[1]) or not goods_filter.has(parts[2]):
            return false
        var rec = origin_ledger.keys[key]
        if not rec is Dictionary or not rec.get("bal") is int or not rec.get("open_day") is int \
                or rec.bal < 0 or rec.open_day < 0 or rec.open_day > origin_ledger.roads[parts[0]].open_day:
            return false
        if not recorded.has(key) or recorded[key].closing != Plan.settle_origin(origin_ledger,parts[0],parts[1],parts[2]):
            return false
    return true


func _valid_origin_pending(pending: Dictionary) -> bool:
    for j in pending.values():
        if not j is Dictionary or not j.get("src") is String or j.src.is_empty():
            return false
        var p = j.get("path")
        if not p is Dictionary or not p.get("cities") is Array or p.cities.is_empty() or p.cities.front() != j.src:
            return false
        if product_mode and (not j.get("pid") is String or not goods_filter.has(j.pid) or not source_ids.has(j.src)):
            return false
        if j.get("sell") != Book.key(j.src, "free", j.get("pid", ""), "sell"):
            return false
    return true


func _valid_unit(j: Dictionary, day: int) -> bool:
    if not j.has_all(["quantity","contract","job_id","src","dest","size","pid","ask","fee","bid",
            "goods","reserved_goods","payer","purpose","buy","sell","path","index","elapsed","freight",
            "eta","state","entered","edge_eta","departure_day","buy_id","sell_id"]):
        return false
    if not j.src is String or j.src.is_empty():
        return false
    var unit_pay_mode: String = j.get("payment_mode", QueueRule.PAY_ARRIVAL)
    if unit_pay_mode != payment_mode:
        return false
    var expected_reserved := float(j.goods)
    if dispatch_payment:
        expected_reserved = 0.0
    if j.quantity != 1 or j.contract > j.job_id or j.contract < 1 or j.src == j.dest \
            or j.size != goods_filter.get(j.pid,0) or j.ask <= 0 or j.ask+j.fee > j.bid \
            or not is_finite(j.ask+j.bid+j.fee) or j.goods != j.ask or j.reserved_goods != expected_reserved \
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
        if product_mode and p.lengths[i] != r.days:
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
        sum += j.reserved_goods+j.freight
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
        var cost: int = unit_ticks * j.size
        if origin_mode:
            var okey := Plan.origin_key(id, j.src, j.get("pid", ""), product_mode)
            var bal := Plan.settle_origin(event.origin_ledger, id, j.src, j.get("pid", ""))
            if id in closed_edges or held.has(okey) or bal < cost:
                if preserve and not id in closed_edges and event.day - j.wait_since >= QueueRule.WAIT:
                    held[okey] = true
                j.eta = event.day + 1 + j.path.days - j.elapsed
                event.delayed[str(j.job_id)] = j.eta
                continue
            Plan.consume_origin(event.origin_ledger, id, j.src, cost, j.get("pid", ""))
            if event.has("origin_used"):
                event.origin_used[okey] = int(event.origin_used.get(okey, 0)) + cost
        else:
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


func _build_origin_ticks(
    prev_ledger: Dictionary,
    next_ledger: Dictionary,
    current_roads: Dictionary,
    used_by_key: Dictionary,
) -> Dictionary:
    var out := {}
    if not next_ledger.keys.has_all(prev_ledger.get("keys", {}).keys()) or not next_ledger.keys.has_all(used_by_key.keys()):
        return {"_invalid": true}
    for okey in next_ledger.keys:
        if not okey is String:
            return {"_invalid": true}
        var parts := Plan.split_key(okey, product_mode)
        if parts.is_empty():
            return {"_invalid": true}
        var edge := parts[0]
        var src := parts[1]
        var pid := parts[2]
        if not current_roads.has(edge) or (product_mode and (not source_ids.has(src) or not goods_filter.has(pid))):
            return {"_invalid": true}
        var prev_bal := 0
        if not prev_ledger.is_empty() and prev_ledger.roads.has(edge):
            prev_bal = Plan.settle_origin(prev_ledger, edge, src, pid)
        var added := 0
        if not edge in closed_edges:
            added = daily_factor * int(current_roads[edge].rank2)
        var cap := maxi(160, 7 * added)
        var overflow := 0
        if not edge in closed_edges:
            overflow = maxi(0, prev_bal + added - cap)
        var used := int(used_by_key.get(okey, 0))
        var closing := prev_bal + added - overflow - used
        var actual_closing := Plan.settle_origin(next_ledger, edge, src, pid)
        if closing < 0 or closing != actual_closing:
            return {"_invalid": true}
        out[okey] = {
            "prev": prev_bal,
            "added": added,
            "overflow": overflow,
            "used": used,
            "closing": closing,
        }
    return out


static func pocket(id: int, freight: bool) -> Array:
    var key := str(id)
    if freight:
        key = "fee_"+key
    return ["escrow","mr5bb:"+key,"goods"]


static func issue(
    orders: Array,
    seq: int,
    event: Dictionary,
    pending: Dictionary,
    legs: Array,
    pay_dispatch := false,
) -> bool:
    for o in orders:
        var first := seq
        for i in o.quantity:
            if seq>=Demand.MAX_DAY or pending.has(str(seq)) or event.day+o.path.days>=Demand.MAX_DAY:
                return false
            var j: Dictionary = o.duplicate()
            j.quantity = 1
            j.merge({"contract":first,"job_id":seq,"goods":o.ask,"reserved_goods":0.0,"freight":0.0,
                "state":"transit","departure_day":event.day,"index":0,"elapsed":0,"eta":0})
            if pay_dispatch:
                j["payment_mode"] = QueueRule.PAY_DISPATCH
                legs.append(Finance.leg(j.payer,Finance.private_account(j.src),j.goods,"infra_goods_dispatch"))
            else:
                legs.append(Finance.leg(j.payer,pocket(seq,false),j.goods,"infra_goods"))
            enter(j,event.day)
            pending[str(seq)] = j
            event.jobs.append(j)
            legs.append(Finance.leg(j.payer,pocket(seq,true),j.fee,"infra_freight"))
            seq += 1
    return true


static func unload(pending: Dictionary, event: Dictionary, legs: Array, pay_dispatch := false) -> void:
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
            var unit_is_dispatch: bool = j.get("payment_mode", QueueRule.PAY_ARRIVAL) == QueueRule.PAY_DISPATCH
            if pay_dispatch != unit_is_dispatch:
                j["payment_mismatch"] = true
            elif not unit_is_dispatch:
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
        if unit.has("payment_mismatch"):
            return {}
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
    var next_ledger := origin_ledger
    if origin_mode and origin_ledger.get("product", false) != product_mode:
        return false
    if product_mode and not _valid_product_ledger():
        return false
    if origin_mode and not _valid_origin_pending(pending):
        return false
    for pending_unit in pending.values():
        if product_mode and not _valid_unit(pending_unit, day):
            return false
        if not pending_unit is Dictionary or pending_unit.get("payment_mode", QueueRule.PAY_ARRIVAL) != payment_mode:
            return false
    if dispatch_payment:
        event["payment_mode"] = payment_mode
    if delivery:
        unload(pending,event,legs,dispatch_payment)
    else:
        var current := _build_roads(w)
        if current.is_empty():
            return false
        if current!=roads or closed_edges!=planner.unavailable:
            next_plan = Plan.new()
            next_plan.rebuilds = planner.rebuilds
            next_plan.refresh(current,closed_edges)
        var held := {}
        var selected := {}
        if origin_mode:
            next_ledger = Plan.charge_origin(origin_ledger,current,closed_edges,daily_factor,day)
            if next_ledger.is_empty():
                return false
            event["ticks"] = {}
            event["origin_ledger"] = next_ledger
            event["origin_used"] = {}
            event["origin_unit"] = "16ticks"
            event["blocked_edges"] = closed_edges.duplicate()
            held = resume_waiting(pending,event)
            if product_mode:
                event["capacity_mode"] = "product"
                event["resume_used"] = event.origin_used.duplicate()
            var supplied = _supplied(m)
            if supplied == null:
                return false
            var cap_view := {}
            selected = next_plan.plan(m,goods_filter,cap_view,ages,supplied,held,unit_ticks,true,next_ledger)
            if selected.is_empty():
                return false
            for o in selected.orders:
                var first_edge: String = o.path.edges[0]
                var cost: int = int(o.quantity) * int(o.size) * unit_ticks
                if not Plan.consume_origin(next_ledger,first_edge,o.src,cost,o.pid):
                    return false
                var okey := Plan.origin_key(first_edge,o.src,o.pid,product_mode)
                event.origin_used[okey] = int(event.origin_used.get(okey,0)) + cost
            var oticks := _build_origin_ticks(origin_ledger,next_ledger,current,event.origin_used)
            if oticks.has("_invalid"):
                return false
            event["origin_ticks"] = oticks
            event["materialized_keys"] = next_ledger.keys.size()
        else:
            event["ticks"] = Plan.charge(ticks,current,closed_edges,daily_factor)
            held = resume_waiting(pending,event)
            var supplied = _supplied(m)
            if supplied == null:
                return false
            selected = next_plan.plan(m,goods_filter,event.ticks,ages,supplied,held)
            if selected.is_empty():
                return false
        next_ages = selected.ages
        event["candidates"] = selected.candidates
        event["skipped"] = selected.skipped
        event["rebuilds"] = next_plan.rebuilds
        if not issue(selected.orders,m.core._purpose_book.next_reservation,event,pending,legs,dispatch_payment):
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
        if origin_mode:
            origin_ledger = next_ledger
            event.erase("origin_ledger")
            event.erase("origin_used")
            ticks = {}
        else:
            ticks = event.ticks
        last_day = day
        shipment = event
    return true
