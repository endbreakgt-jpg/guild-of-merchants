extends RefCounted
const Policy = preload("res://scripts/mr5b_policy.gd")
const Finance = preload("res://scripts/finance_system.gd")
const Demand = preload("res://scripts/purpose_order_demand.gd")
var sequence := 0
var visits := {}
var inquiries := {}
var arrivals := []
var fulfilled := {}
var last_move := {}


func payload(m, id: String) -> Dictionary:
    var w: World = m.w
    var a: Dictionary = m._actor(id)
    var reader = m.npc_intel[id]
    var area: Dictionary = m.areas[id]
    var local: Dictionary = reader.known(w, a, a.city).rows
    var sizes := {}
    var fresh := {}
    for row in local.values():
        sizes[row.pid] = w.products[row.pid].size
        fresh[row.pid] = m.core._purpose_orders._demand.fresh(row.pid)
    var neighbors := {}
    for dst in m.neighbors(a.city):
        var fares := []
        for units in range(a.cap + 1):
            var fare: Dictionary = m.route(a.city, dst, units, id)
            if fare.is_empty():
                break
            fares.append(fare)
        if fares.size() != a.cap + 1:
            continue
        var known: Dictionary = reader.known(w, a, dst)
        known.merge({"fares": fares, "core": area[dst] < 3,
            "gap": w.day - visits.get(id, {}).get(dst, w.day - 14)})
        neighbors[dst] = known
    return {"guard":m.profit_mode!="off","local": local, "neighbors": neighbors, "cash": a.cash, "cap": a.cap,
        "sizes": sizes, "fresh": fresh, "outer": area[a.city] == 3}


# Current private balances and live destination terms never enter Policy.choose.
func _job(m, line: Dictionary, src: String, dst: String, days: int, budget: Dictionary) -> Dictionary:
    var w: World = m.w
    var book: Dictionary = m.core._purpose_book.open
    var offers: Dictionary = m.core._regional_offers
    for side in ["buy", "sell"]:
        var key: String = line[side]
        var o: Dictionary = book.get(key, {})
        var offer: Dictionary = offers.get(key, {})
        if o.is_empty() or offer.is_empty() or o.id != line[side + "_id"] or o.updated != w.day \
                or o.pid != line.pid or o.side != side or o.city != (dst if side == "buy" else src) \
                or offer.order_id != o.id or offer.quantity != o.open_qty or offer.day != w.day:
            return {"error":"stale"}
    var payer := Demand.account(dst, line.purpose)
    var source := Finance.private_account(src)
    if book[line.buy].payer != payer or book[line.sell].payer != source \
            or not m.core._purpose.eligible(dst, line.pid, line.purpose):
        return {"error":"payer"}
    var limit: int = w.get_market_external_stock(src, line.pid).get("purchase_limit", 0)
    var ask: float = offers[line.sell].price
    var bid := minf(offers[line.buy].price, line.bid)
    var ceiling := mini(limit, mini(line.quantity, mini(book[line.sell].open_qty, book[line.buy].open_qty)))
    if ceiling <= 0 or ask != line.ask:
        return {"error":"protection"}
    for account in [payer, source]:
        if not budget.has(account):
            budget[account] = Finance.available(w, account)
    var quote := Policy.terms(ceiling, line.size, days, ask, bid, budget[payer], budget[source],
        w.cities[dst].rank, w.cities[src].rank)
    if quote.is_empty():
        return {"error":"budget" if not Policy.terms(ceiling, line.size, days, ask, bid).is_empty() else "price"}
    var reward_payer := payer if quote.origin == "buy" else source
    budget[payer] -= quote.goods
    budget[reward_payer] -= quote.reward
    quote.merge({"pid": line.pid, "size": line.size, "purpose": line.purpose, "ask": ask, "bid": bid,
        "payer": payer, "reward_payer": reward_payer, "buy": line.buy, "sell": line.sell,
        "buy_id": line.buy_id, "sell_id": line.sell_id, "buy_day": line.buy_day, "sell_day": line.sell_day})
    return quote


func escrow(m) -> float:
    var total := 0.0
    var seen := {}
    var receipts: Dictionary = m.core._purpose_book.reservations
    if m.relay != null:
        total += m.relay.escrow(m,receipts,seen)
        if not is_finite(total):
            return NAN
    for a in m.w.traders:
        if not m.areas.has(a.id) or (m.relay != null and not m.relay.assignment(a.id).is_empty()):
            continue
        if not a.cargo.is_empty() or a.enroute != a.has("carrier_job"):
            return NAN
        if not a.enroute:
            continue
        var trip: Dictionary = a.carrier_job
        if trip.actor != a.id or a.dest != trip.dest or a.arrival_day != trip.eta or a.city != trip.src or trip.eta < m.w.day:
            return NAN
        var units := 0
        for j in trip.jobs:
            var key := str(j.job_id)
            if seen.has(key) or receipts.get(key, {}) != receipt(j) or j.actor != a.id or j.dest != a.dest \
                    or j.goods != j.ask * j.quantity or j.reward != 3.0 + 0.25 * j.quantity * j.size * (trip.eta - trip.departure_day) \
                    or j.eta != trip.eta or j.src != a.city or j.quantity <= 0 or j.size != m.w.products[j.pid].size \
                    or j.reserved_goods != j.goods or j.reserved_reward != j.reward or j.goods <= 0 or j.reward <= 0:
                return NAN
            seen[key] = true
            units += j.size * j.quantity
            total += j.goods + j.reward
        if units != trip.load_used or units > a.cap:
            return NAN
    if m.background != null:
        total += m.background.escrow(m, receipts, seen)
    return total if seen.size() == receipts.size() else NAN


static func receipt(j: Dictionary) -> Dictionary:
    return {"id": j.job_id, "city": j.dest, "key": j.buy, "buy_id": j.buy_id, "purpose": j.purpose,
        "pid": j.pid, "eta": j.eta, "remaining": j.quantity, "state":"reserved"}


func _market(m, trip: Dictionary, delivery: bool, fault: String, reference := false) -> Dictionary:
    var w: World = m.w
    var core = m.core
    var book: Dictionary = core._purpose_book.duplicate(true)
    var stock := w.stock.duplicate(true)
    var price := w.price.duplicate(true)
    var purpose = core._purpose.fork()
    var fills := {}
    var register := []
    var city: String = trip.dest if delivery else trip.src
    var batch: bool = trip.get("background", false)
    var physical := {}
    var touched := {}
    for j in trip.jobs:
        if batch:
            city = j.dest if delivery else j.src
            physical[city] = true
            touched[city] = true
            touched[j.dest] = true
        var p: String = j.pid
        var key := str(j.job_id)
        if delivery:
            if book.reservations.get(key, {}) != receipt(j) or fulfilled.has(key):
                return {}
            book.reservations.erase(key)
            var order: Dictionary = book.open.get(j.buy, {})
            if order.get("id") == j.buy_id:
                if order.reserved < j.quantity:
                    return {}
                order.reserved -= j.quantity
                order.delivered += j.quantity
            if not stock[city].has(p):
                register.append([city, p] if batch else p)
                stock[city][p] = core._market_fields(city, p)
                stock[city][p].qty = 0.0
                price[city][p] = core._regional_reference[city][p]
                purpose.rows[city][p] = {"free":0.0, "assigned":{}, "last_used":{}, "protected":0.0, "handoff":0.0}
            var assigned: Dictionary = purpose.rows[city][p].assigned
            assigned[j.purpose] = assigned.get(j.purpose, 0.0) + j.quantity
            stock[city][p].qty += j.quantity
        else:
            if book.next_reservation != j.job_id or book.reservations.has(key) or j.job_id >= Demand.MAX_DAY:
                return {}
            book.next_reservation += 1
            book.reservations[key] = receipt(j)
            fills[j.sell] = fills.get(j.sell, 0) + j.quantity
            fills[j.buy] = fills.get(j.buy, 0) + j.quantity
            stock[city][p].qty -= j.quantity
            purpose.rows[city][p].free -= j.quantity
    if fault in ["receipt","goods"]:
        return {}
    var quantities := {}
    for c in stock:
        quantities[c] = {}
        for p in stock[c]:
            quantities[c][p] = stock[c][p].qty
    if not purpose.valid(quantities) or price != core._regional.market_references(stock):
        return {}
    var affected := [city] if delivery else [city, trip.dest]
    var next := {"stock":stock, "price":price, "purpose":purpose, "candidate_book":book, "register":register}
    var request := {"city":city, "affected":affected, "fills":fills}
    if batch:
        request.affected = touched.keys()
        request["physical"] = physical.keys()
    if not m._replan(next, request, reference) or fault == "forecast":
        return {}
    return next


func _commit(m, a: Dictionary, trip: Dictionary, delivery: bool, fault: String) -> bool:
    var w: World = m.w
    var core = m.core
    if m.relay != null and not m.relay.assignment(a.id).is_empty():
        return false
    if not m.areas.has(a.id) or not is_same(a, m._actor(a.id)) or trip.get("actor") != a.id:
        return false
    if delivery:
        if not a.enroute or not is_same(a.get("carrier_job"), trip) or a.arrival_day != w.day:
            return false
    elif a.enroute or m.active_id != a.id or trip.get("serial") != m.serial or trip.departure_day != w.day \
            or trip.src != a.city or trip.movement_id != sequence + 1 or last_move.get(a.id) == w.day \
            or trip.fare.is_empty() or m.route(a.city, trip.dest, trip.load_used, a.id) != trip.fare:
        return false
    if not m.valid_funds(w._market_trial_funds()) or not core._validate_market(w.stock, w.price, w._market_trial_funds()).ok:
        return false
    var actor := Finance.actor(a)
    var legs := []
    var staged := {}
    if not delivery:
        staged = {"npc_id":a.id, "job":trip}
        legs.append(Finance.leg(actor, Finance.private_account(trip.dest), trip.fare.travel, "mr4_travel"))
        legs.append(Finance.leg(actor, Finance.public_account(trip.dest), trip.fare.tax + trip.fare.toll, "mr4_road"))
    for j in trip.jobs:
        var g := Finance.commercial_escrow(a, j, "goods")
        var r := Finance.commercial_escrow(a, j, "reward")
        if delivery:
            legs.append(Finance.leg(g, Finance.private_account(trip.src), j.goods, "mr5b_goods"))
            legs.append(Finance.leg(r, actor, j.reward, "mr5b_reward"))
        else:
            legs.append(Finance.leg(j.payer, g, j.goods, "mr5b_goods"))
            legs.append(Finance.leg(j.reward_payer, r, j.reward, "mr5b_reward"))
    var settlement := Finance._prepare_settlement(w, legs, staged, false, false, true)
    if not settlement.ok or fault == "finance":
        return false
    var next := {}
    if not trip.jobs.is_empty():
        next = _market(m, trip, delivery, fault)
        if next.is_empty():
            return false
    if not fault.is_empty():
        return false
    # No signals, yields or fallible operations between the first write and publication.
    if not next.is_empty():
        for p in next.register:
            core._markets[trip.dest][p] = core._market_fields(trip.dest, p)
            core._registered_since.get_or_add(trip.dest, {})[p] = w.day
        w.stock = next.stock
        w.price = next.price
        core._purpose = next.purpose
        core._purpose_book = next.book
        core._regional_offers = next.offers
        core._external = next.external
        m.deferred = next.deferred
        m.closed = next.closed
    m._settle(settlement.writes)
    var event := {"actor":a.id, "trip":trip.duplicate(true), "day":w.day, "delivery":delivery,
        "changes":next.get("changes",{}), "scans":next.get("scans",0), "days":next.get("days",0)}
    if delivery:
        for j in trip.jobs:
            fulfilled[str(j.job_id)] = [j.buy_id, j.sell_id, w.day, j.quantity]
        a.erase("carrier_job")
        m._arrive(a)
        arrivals.append(event)
    else:
        sequence = trip.movement_id
        last_move[a.id] = w.day
        a.carrier_job = trip
        m._visit(a.id)
        a.enroute = true
        a.dest = trip.dest
        a.arrival_day = trip.eta
        m.npc_events.append(event)
    m.serial += 1
    return true


func _offer(m, a: Dictionary, plan: Dictionary, rejected: Array) -> Dictionary:
    var src: String = a.city
    var dst: String = plan.dest
    var initial_fare: Dictionary = m.route(src, dst, 0, a.id)
    if initial_fare.is_empty():
        return {}
    var days: int = initial_fare.days
    var budget := {}
    var jobs := []
    var units := 0
    if sequence >= Demand.MAX_DAY:
        return {}
    for line in plan.cart:
        var j := _job(m, line, src, dst, days, budget)
        if j.has("error"):
            rejected.append([line.buy, j.error])
            continue
        units += j.size * j.quantity
        j.merge({"actor":a.id, "src":src, "dest":dst, "departure_day":m.w.day, "eta":m.w.day + days,
            "job_id":m.core._purpose_book.next_reservation + jobs.size(), "movement_id":sequence + 1,
            "settlement_model":Finance.COMMERCIAL, "reserved_goods":0.0, "reserved_reward":0.0})
        jobs.append(j)
    if jobs.is_empty() and not plan.cart.is_empty():
        return {}
    var fare: Dictionary = m.route(src, dst, units, a.id)
    if fare.is_empty() or fare.total > a.cash:
        return {}
    if m.profit_mode!="off" and not jobs.is_empty() and not preload("res://scripts/mr5b_profit_policy.gd").direct(jobs,fare.total):
        rejected.append([dst,"loss"])
        return {}
    return {"serial":m.serial, "actor":a.id, "src":src, "dest":dst, "departure_day":m.w.day, "eta":m.w.day + days,
        "movement_id":sequence + 1, "movement_kind":"mixed", "jobs":jobs, "fare":fare, "load_used":units}


func act(m, id: String, entry: Dictionary, fault := "") -> bool:
    var a: Dictionary = m._actor(id)
    var day: int = m.w.day
    if a.enroute:
        entry.reason = "transit"
        return a.arrival_day > day
    if last_move.get(id) == day or inquiries.get(id) == day or m.active_id != id or not m.ready():
        return false
    m._visit(id)
    visits.get_or_add(id, {})[a.city] = day
    var stamp: Dictionary = m.stamp(id)
    var data := payload(m, id)
    var plan := Policy.choose(data)
    entry.plan = plan
    entry.reason = plan.reason
    for c in data.neighbors:
        var d: Dictionary = data.neighbors[c]
        entry.intel[c] = [d.source, d.observed, d.received]
    if m.auto_enabled and (not plan.has("dest") or plan.cart.is_empty()):
        if not m.try_auto(id,entry,fault):
            return false
        if entry.reason == "relay_accepted":
            inquiries[id] = day
            return true
        if m.position_mode in ["reposition_v1", "both_v1"]:
            var search := preload("res://scripts/mr5b_position.gd").evaluate(m, id, data)
            if m.position_observe:
                entry["position"] = search
            if not search.best.is_empty():
                plan = {"dest": search.best.y, "cart": [], "reason": "reposition"}
                entry.plan = plan
                entry.reason = plan.reason
    if not plan.has("dest"):
        return true
    var start := Time.get_ticks_usec()
    if not plan.cart.is_empty():
        inquiries[id] = day
    var trip := _offer(m, a, plan, entry.rejected)
    for alternative in plan.get("alternatives",[]):
        if not trip.is_empty():
            break
        trip = _offer(m,a,alternative,entry.rejected)
        if not trip.is_empty():
            entry.plan = alternative
    if trip.is_empty():
        entry.reason = "declined"
        if m.auto_enabled and not plan.cart.is_empty():
            return m.try_auto(id,entry,fault)
        return true
    if fault == "quote" or stamp != m.stamp(id) or not _commit(m, a, trip, false, fault):
        return false
    m.npc_events.back()["usec"] = Time.get_ticks_usec() - start
    return true


func deliver(m, a: Dictionary, fault := "") -> bool:
    if not a.enroute or a.arrival_day != m.w.day or not a.has("carrier_job"):
        return false
    var start := Time.get_ticks_usec()
    if not _commit(m, a, a.carrier_job, true, fault):
        return false
    arrivals.back()["usec"] = Time.get_ticks_usec() - start
    return true
