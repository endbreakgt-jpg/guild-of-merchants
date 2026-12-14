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
    for dst in w.adj[a.city]:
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
    return {"local": local, "neighbors": neighbors, "cash": a.cash, "cap": a.cap,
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
