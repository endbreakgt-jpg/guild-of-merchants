extends RefCounted

const UNIT := 80
var roads := {}
var closed_edges := []
var ticks := {}
var last_day := 118
var cargo := {}
var goods_filter := {}


var _factor := 2


func coefficient() -> String:
    return "0.025" if _factor == 1 else "0.05"


func configure(w: World, factor := 2) -> bool:
    if not factor in [1, 2] or not roads.is_empty() or w.day != 119:
        return false
    _factor = factor
    for r in w.routes:
        if roads.has(r.route_id) or r.days <= 0:
            return false
        roads[r.route_id] = {"a":r.from, "b":r.to, "days":r.days,
            "rank2":int(w.cities[r.from].rank) + int(w.cities[r.to].rank)}
        ticks[r.route_id] = 0
    return not roads.is_empty()


func quotas(day: int, factor := 2) -> Dictionary:
    if day != last_day + 1 or not factor in [1, 2, 4]:
        return {}
    var remainder := {}
    var slots := {}
    for id in roads:
        if id in closed_edges:
            remainder[id] = ticks[id]
            continue
        var t: int = ticks[id] + roads[id].rank2 * factor
        remainder[id] = t % UNIT
        if t >= UNIT:
            slots[id] = t / UNIT
    return {"ticks":remainder, "slots":slots}


const Finance = preload("res://scripts/finance_system.gd")
const Demand = preload("res://scripts/purpose_order_demand.gd")
const Book = preload("res://scripts/purpose_order_book.gd")
const Dispatch = preload("res://scripts/mr5b_dispatch.gd")


func select_jobs(m, slots: Dictionary) -> Dictionary:
    var choices := []
    var left := {}
    var budget := {}
    var rejected := {"supply":0, "price":0, "purpose":0, "funds":0, "protection":0}
    if slots.is_empty():
        return {"jobs":[], "unused":{}, "rejected":rejected}
    var orders: Dictionary = m.core._purpose_book.open
    var offers: Dictionary = m.core._regional_offers
    var buyers := {}
    for key in orders:
        var o: Dictionary = orders[key]
        if o.side == "buy" and (goods_filter.is_empty() or goods_filter.has(o.pid)):
            buyers.get_or_add(o.city, []).append(key)
    for id in slots:
        if id in closed_edges or not roads.has(id):
            return {}
        var road: Dictionary = roads[id]
        for dst in [road.a, road.b]:
            var src: String = road.b if dst == road.a else road.a
            for key in buyers.get(dst, []):
                var b: Dictionary = orders[key]
                var sell := Book.key(src, "free", b.pid, "sell")
                var s: Dictionary = orders.get(sell, {})
                if s.is_empty() or not m.w.stock[src].has(b.pid):
                    rejected.supply += 1
                    continue
                var payer := Demand.account(dst, b.purpose)
                if not m.core._purpose.eligible(dst, b.pid, b.purpose) or b.payer != payer \
                        or s.payer != Finance.private_account(src):
                    rejected.purpose += 1
                    continue
                for k in [sell, key]:
                    var offer: Dictionary = offers.get(k, {})
                    if offer.get("order_id") != orders[k].id or offer.day != m.w.day \
                            or offer.quantity != orders[k].open_qty or orders[k].updated != m.w.day:
                        return {}
                var ask: float = offers[sell].price
                if ask > offers[key].price:
                    rejected.price += 1
                    continue
                if not left.has(sell):
                    var view: Dictionary = m.w.get_market_external_stock(src, b.pid)
                    left[sell] = mini(s.open_qty, view.purchase_limit) if view.registered else 0
                if left[sell] <= 0:
                    rejected.protection += 1
                    continue
                left[key] = b.open_qty
                if not budget.has(payer):
                    budget[payer] = Finance.available(m.w, payer)
                if budget[payer] < ask:
                    rejected.funds += 1
                    continue
                choices.append({"src":src, "dest":dst, "route":id, "pid":b.pid, "purpose":b.purpose,
                    "buy":key, "sell":sell, "buy_id":b.id, "sell_id":s.id, "issued":b.issued,
                    "payer":payer, "ask":ask, "departure_day":m.w.day, "eta":m.w.day + road.days})
    var unused := slots.duplicate()
    var selected := allocate(choices, unused, left, budget)
    return {"jobs":selected, "unused":unused,
        "rejected":rejected, "candidates":choices.size()}


static func allocate(choices: Array, slots: Dictionary, left: Dictionary, budget: Dictionary) -> Array:
    # Stable tie order. Only the outstanding need changes between picks.
    choices.sort_custom(func(a, b):
        for field in ["issued", "buy_id", "src", "route"]:
            if a[field] != b[field]:
                return a[field] < b[field]
        return false)
    var jobs := []
    while true:
        var best := {}
        var need := 0
        for j in choices:
            if slots[j.route] > 0 and left[j.sell] > 0 and left[j.buy] > need and budget[j.payer] >= j.ask:
                best = j
                need = left[j.buy]
        if best.is_empty():
            return jobs
        if not best.has("quantity"):
            best.quantity = 0
            jobs.append(best)
        best.quantity += 1
        slots[best.route] -= 1
        left[best.sell] -= 1
        left[best.buy] -= 1
        budget[best.payer] -= best.ask
    return jobs


var shipment := {}
var arrival := {}


func escrow(m, receipts: Dictionary, seen: Dictionary) -> float:
    var total := 0.0
    for key in cargo:
        var j: Dictionary = cargo[key]
        var road: Dictionary = roads.get(j.route, {})
        if seen.has(key) or key != str(j.job_id) or receipts.get(key, {}) != Dispatch.receipt(j) \
                or road.is_empty() or j.src == j.dest or not j.src in [road.a, road.b] \
                or not j.dest in [road.a, road.b] or j.eta != j.departure_day + road.days \
                or j.eta < m.w.day or j.departure_day > last_day or j.state != "transit" \
                or j.quantity <= 0 or not j.quantity is int or not is_finite(j.ask) or j.ask <= 0 \
                or j.goods != j.ask * j.quantity or j.goods != j.reserved_goods \
                or j.payer != Demand.account(j.dest, j.purpose) \
                or j.buy != Book.key(j.dest, j.purpose, j.pid, "buy") \
                or j.sell != Book.key(j.src, "free", j.pid, "sell") \
                or j.job_id >= m.core._purpose_book.next_reservation:
            return NAN
        seen[key] = true
        total += j.goods
    return total


func process(m, delivery: bool, fault := "", reference := false) -> bool:
    var w: World = m.w
    var day := w.day
    if not m.stopped.is_empty() or not m.valid_funds(w._market_trial_funds()) \
            or not m.core._validate_market(w.stock, w.price, w._market_trial_funds()).ok:
        return false
    var start := Time.get_ticks_usec()
    var event := {"day":day, "jobs":[], "scans":0, "days":0, "changes":{}}
    if delivery:
        if last_day != day - 1 or arrival.get("day") == day:
            return false
        for j in cargo.values():
            if j.eta == day:
                event.jobs.append(j)
    else:
        var quota := quotas(day, _factor)
        if quota.is_empty():
            return false
        var selected := select_jobs(m, quota.slots)
        if selected.is_empty():
            return false
        event.merge(quota)
        event.merge(selected, true)
    event["match_usec"] = Time.get_ticks_usec() - start
    var pending := cargo.duplicate(true)
    var legs := []
    var seq: int = m.core._purpose_book.next_reservation
    for j in event.jobs:
        if not delivery:
            j["job_id"] = seq
            seq += 1
            j["goods"] = j.quantity * j.ask
            j["reserved_goods"] = 0.0
            j["state"] = "transit"
            pending[str(j.job_id)] = j
        var account := ["escrow", "mr5bb:" + str(j.job_id), "goods"]
        if delivery:
            legs.append(Finance.leg(account, Finance.private_account(j.src), j.goods, "mr5bb_goods"))
        else:
            legs.append(Finance.leg(j.payer, account, j.goods, "mr5bb_goods"))
    var settlement := Finance._prepare_settlement(w, legs, {"background":pending}, false, false, true)
    if not settlement.ok or fault == "finance":
        return false
    var core = m.core
    if not event.jobs.is_empty():
        var first: Dictionary = event.jobs.front()
        var batch := {"src":first.src, "dest":first.dest, "jobs":event.jobs, "background":true}
        var next: Dictionary = m.dispatch._market(m, batch, delivery, fault, reference)
        if next.is_empty() or not fault.is_empty():
            return false
        if not delivery:
            for j in event.jobs:
                var row: Dictionary = next.purpose.rows[j.src][j.pid]
                var held: float = next.external.protection[j.src].get(j.pid, row.protected)
                if row.free - row.handoff < held - 1e-8:
                    # Discard the whole conflicting proposal, only expire today's slots.
                    event.rejected.protection += event.jobs.size()
                    event.jobs = []
                    event.unused = event.slots.duplicate()
                    _close(event, start)
                    return true
        for field in ["changes", "scans", "days"]:
            event[field] = next[field]
        for pair in next.register:
            core._markets[pair[0]][pair[1]] = core._market_fields(pair[0], pair[1])
            core._registered_since.get_or_add(pair[0], {})[pair[1]] = day
        w.stock = next.stock
        w.price = next.price
        core._purpose = next.purpose
        core._purpose_book = next.book
        core._regional_offers = next.offers
        core._external = next.external
        m.deferred = next.deferred
        m.closed = next.closed
        m._settle(settlement.writes)
        for j in event.jobs:
            if delivery:
                pending.erase(str(j.job_id))
        cargo = pending
        m.serial += 1
    elif not fault.is_empty():
        return false
    if delivery:
        event["usec"] = Time.get_ticks_usec() - start
        arrival = event
    else:
        _close(event, start)
    return true


func _close(event: Dictionary, start: int) -> void:
    ticks = event.ticks
    last_day = event.day
    event["usec"] = Time.get_ticks_usec() - start
    shipment = event
