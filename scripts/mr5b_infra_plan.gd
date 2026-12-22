extends RefCounted

const F = preload("res://scripts/finance_system.gd")
const Demand = preload("res://scripts/purpose_order_demand.gd")
const Book = preload("res://scripts/purpose_order_book.gd")

var network := {}
var paths := {}
var unavailable := []
var rebuilds := 0


static func earlier(a: Dictionary, b: Dictionary) -> bool:
    if a.days != b.days:
        return a.days < b.days
    if a.edges.size() != b.edges.size():
        return a.edges.size() < b.edges.size()
    return a.edges < b.edges


# Positive travel times. Keep immutable path snapshots for existing shipments.
func refresh(roads: Dictionary, closed: Array) -> void:
    if network == roads and closed == unavailable:
        return
    network = roads.duplicate(true)
    unavailable = closed.duplicate()
    rebuilds += 1
    var graph := {}
    paths = {}
    for id in roads:
        var r: Dictionary = roads[id]
        if id not in closed:
            graph.get_or_add(r.a, {})[id] = r.b
            graph.get_or_add(r.b, {})[id] = r.a
    for src in graph:
        var best := {}
        var queue := [{"days":0, "edges":[], "cities":[src], "lengths":[]}]
        while not queue.is_empty():
            queue.sort_custom(earlier)
            var current: Dictionary = queue.pop_front()
            var city: String = current.cities.back()
            if best.has(city):
                continue
            current["root_days"] = sqrt(current.days)
            best[city] = current
            for id in graph[city]:
                var dest: String = graph[city][id]
                if not best.has(dest):
                    var t: int = roads[id].days
                    queue.append({"days":current.days+t, "edges":current.edges+[id],
                        "cities":current.cities+[dest], "lengths":current.lengths+[t]})
        paths[src] = best


static func charge(old: Dictionary, roads: Dictionary, closed: Array, factor := 1) -> Dictionary:
    var result := {}
    for id in roads:
        var add: int = factor*roads[id].rank2
        var amount: int = old.get(id, 0)
        if not id in closed:
            amount = mini(maxi(80, 7*add), amount+add)
        result[id] = amount
    return result


static func higher(a: Dictionary, b: Dictionary) -> bool:
    if a.score != b.score:
        return a.score > b.score
    if a.need != b.need:
        return a.need > b.need
    if a.path.days != b.path.days:
        return a.path.days < b.path.days
    if a.buy_id != b.buy_id:
        return a.buy_id < b.buy_id
    return a.sell_id < b.sell_id


static func score(ask: float, bid: float, fee: float, age: int) -> float:
    return (bid-ask-fee)/maxf(ask, 1e-9)+0.01*mini(age,20)


static func allocate(options: Array, capacity: Dictionary, left: Dictionary, cash: Dictionary) -> Array:
    options.sort_custom(higher)
    var picked := {}
    var first := {}
    for pass_index in 2:
        for v in options:
            if pass_index == 0 and first.has(v.buy):
                continue
            var edge: String = v.path.edges[0]
            var cost: float = v.ask+v.fee
            var units: int = v.size*8
            if cost > v.bid:
                continue
            var n := mini(left[v.buy], left[v.sell])
            n = mini(n, floori(float(capacity[edge])/units))
            n = mini(n, floori(cash[v.payer]/cost))
            if n <= 0:
                continue
            if pass_index == 0:
                n = 1
                first[v.buy] = true
            var key := [v.buy_id,v.sell_id]
            var order: Dictionary = picked.get_or_add(key, v.merged({"quantity":0}))
            order.quantity += n
            left[v.buy] -= n
            left[v.sell] -= n
            capacity[edge] -= units*n
            cash[v.payer] -= cost*n
    return picked.values()


static func age(previous: Dictionary, key: String, arrived: Dictionary) -> int:
    if arrived.has(key):
        return 0
    return previous.get(key,-1)+1


func plan(m, sizes: Dictionary, capacity: Dictionary, previous: Dictionary, arrived: Dictionary, held := {}) -> Dictionary:
    var orders: Dictionary = m.core._purpose_book.open
    var offers: Dictionary = m.core._regional_offers
    var sellers := {}
    var buyers := []
    var left := {}
    var cash := {}
    var ages := {}
    var options := []
    var skip := {"route":0, "price":0, "capacity":0, "funds":0, "protection":0, "supply":0}
    for key in orders:
        var o: Dictionary = orders[key]
        if not sizes.has(o.pid):
            continue
        var offer: Dictionary = offers.get(key,{})
        if offer.get("order_id") != o.id or offer.day != m.w.day or o.updated != m.w.day \
                or offer.quantity != o.open_qty or o.open_qty <= 0 or not is_finite(offer.price) or offer.price <= 0 \
                or key != Book.key(o.city,o.purpose,o.pid,o.side):
            return {}
        left[key] = o.open_qty
        if o.side == "buy":
            if o.payer != Demand.account(o.city,o.purpose) or not m.core._purpose.eligible(o.city,o.pid,o.purpose):
                return {}
            buyers.append(key)
            ages[key] = age(previous,key,arrived)
            if not cash.has(o.payer):
                cash[o.payer] = F.available(m.w,o.payer)
        elif o.side == "sell" and o.purpose == "free":
            if o.payer != F.private_account(o.city):
                return {}
            var view: Dictionary = m.w.get_market_external_stock(o.city,o.pid)
            if not view.get("registered",false) or view.purchase_limit < 1:
                skip.protection += 1
                continue
            left[key] = mini(o.open_qty,view.purchase_limit)
            sellers.get_or_add(o.pid,[]).append(key)
    for key in buyers:
        var b: Dictionary = orders[key]
        if not sellers.has(b.pid):
            skip.supply += 1
        for sell in sellers.get(b.pid,[]):
            var s: Dictionary = orders[sell]
            if s.city == b.city:
                continue
            var path: Dictionary = paths.get(s.city,{}).get(b.city,{})
            if path.is_empty():
                skip.route += 1
                continue
            var ask: float = offers[sell].price
            var bid: float = offers[key].price
            var size: int = sizes[b.pid]
            var fee: float = 0.05*size*path.root_days
            if ask+fee > bid:
                skip.price += 1
            elif cash[b.payer] < ask+fee:
                skip.funds += 1
            elif held.has(path.edges[0]) or capacity[path.edges[0]] < size*8:
                skip.capacity += 1
            else:
                options.append({"buy":key,"sell":sell,"src":s.city,"dest":b.city,"purpose":b.purpose,
                    "buy_id":b.id,"sell_id":s.id,"pid":b.pid,"payer":b.payer,"issued":b.issued,
                    "size":size,"path":path,"fee":fee,"ask":ask,"bid":bid,"need":b.open_qty,
                    "score":score(ask,bid,fee,ages[key])})
    return {"orders":allocate(options,capacity,left,cash),"ages":ages,"candidates":options.size(),"skipped":skip}
