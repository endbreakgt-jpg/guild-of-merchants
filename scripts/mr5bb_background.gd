extends RefCounted

const UNIT := 80
var roads := {}
var ticks := {}
var last_day := 118
var cargo := {}


func configure(w: World) -> bool:
    if not roads.is_empty() or w.day != 119:
        return false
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
        if o.side == "buy":
            buyers.get_or_add(o.city, []).append(key)
    for id in slots:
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
