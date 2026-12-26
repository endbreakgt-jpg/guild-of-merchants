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


# Origin-keyed lazy accumulator (16 ticks/size, cap = max(160, 7 * add), add = factor * rank2).
# Key format matches ET-3b contract: "<edge_id>|<origin_city_id>".
# Only road states (30 roads) are updated daily; individual (edge, origin) keys materialize on demand.
static func origin_key(edge: String, origin: String) -> String:
    return edge + "|" + origin


static func new_origin_ledger() -> Dictionary:
    return {"roads": {}, "keys": {}, "unit_ticks": 16}


static func _ensure_road_state(ledger: Dictionary, edge: String, day: int) -> Dictionary:
    if not ledger.roads.has(edge):
        ledger.roads[edge] = {
            "last_day": day - 1,
            "open_day": 0,
            "unused_bal": 0,
            "last_add": 0,
            "last_cap": 160,
            "segments": [],
        }
    return ledger.roads[edge]


static func charge_origin(old: Dictionary, roads: Dictionary, closed: Array, factor: int, day: int) -> Dictionary:
    var next: Dictionary = new_origin_ledger() if old.is_empty() else old.duplicate(true)
    if next.get("unit_ticks", 16) != 16:
        return {}
    for id in roads:
        var r: Dictionary = roads[id]
        var add: int = factor * int(r.rank2)
        var cap: int = maxi(160, 7 * add)
        var rs: Dictionary = _ensure_road_state(next, id, day)
        # Same-day re-invocation guard: never double-add.
        if rs.last_day == day:
            continue
        rs.last_add = add
        rs.last_cap = cap
        if not id in closed:
            rs.unused_bal = mini(cap, int(rs.unused_bal) + add)
            var segs: Array = rs.segments
            if segs.is_empty() or segs.back().add != add or segs.back().cap != cap:
                segs.append({"start": rs.open_day, "end": rs.open_day + 1, "add": add, "cap": cap})
            else:
                segs.back().end += 1
            rs.open_day += 1
        rs.last_day = day
    return next


static func settle_origin(ledger: Dictionary, edge: String, origin: String) -> int:
    if origin.is_empty() or not ledger.roads.has(edge):
        return -1
    var key := origin_key(edge, origin)
    var rs: Dictionary = ledger.roads[edge]
    if not ledger.keys.has(key):
        return int(rs.unused_bal)
    var rec: Dictionary = ledger.keys[key]
    var bal: int = int(rec.bal)
    var cur: int = int(rec.open_day)
    if cur < int(rs.open_day):
        for seg in rs.segments:
            if seg.end > cur:
                var steps: int = int(seg.end) - maxi(cur, int(seg.start))
                bal = mini(int(seg.cap), bal + steps * int(seg.add))
                cur = int(seg.end)
    return bal


static func materialize_origin(ledger: Dictionary, edge: String, origin: String) -> int:
    var bal := settle_origin(ledger, edge, origin)
    if bal < 0:
        return -1
    var key := origin_key(edge, origin)
    ledger.keys[key] = {"bal": bal, "open_day": int(ledger.roads[edge].open_day)}
    return bal


static func consume_origin(ledger: Dictionary, edge: String, origin: String, cost: int) -> bool:
    if cost < 0:
        return false
    var bal := settle_origin(ledger, edge, origin)
    if bal < cost:
        return false
    var key := origin_key(edge, origin)
    ledger.keys[key] = {"bal": bal - cost, "open_day": int(ledger.roads[edge].open_day)}
    return true


static func origin_capacity_map(ledger: Dictionary, options: Array) -> Dictionary:
    var out := {}
    for v in options:
        var edge: String = v.path.edges[0]
        var key := origin_key(edge, v.src)
        if not out.has(key):
            out[key] = settle_origin(ledger, edge, v.src)
    return out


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


static func allocate(
    options: Array,
    capacity: Dictionary,
    left: Dictionary,
    cash: Dictionary,
    unit_ticks := 8,
    origin_mode := false,
) -> Array:
    options.sort_custom(higher)
    var picked := {}
    var first := {}
    for pass_index in 2:
        for v in options:
            if pass_index == 0 and first.has(v.buy):
                continue
            var edge: String = v.path.edges[0]
            var cap_key: String = origin_key(edge, v.src) if origin_mode else edge
            var cost: float = v.ask+v.fee
            var units: int = v.size*unit_ticks
            if cost > v.bid:
                continue
            var n := mini(left[v.buy], left[v.sell])
            n = mini(n, floori(float(capacity.get(cap_key, 0))/units))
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
            capacity[cap_key] -= units*n
            cash[v.payer] -= cost*n
    return picked.values()


static func age(previous: Dictionary, key: String, arrived: Dictionary) -> int:
    if arrived.has(key):
        return 0
    return previous.get(key,-1)+1


func plan(
    m,
    sizes: Dictionary,
    capacity: Dictionary,
    previous: Dictionary,
    arrived: Dictionary,
    held := {},
    unit_ticks := 8,
    origin_mode := false,
    origin_ledger := {},
) -> Dictionary:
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
            var first_edge: String = path.edges[0]
            var cap_key: String = origin_key(first_edge, s.city) if origin_mode else first_edge
            if origin_mode and not origin_ledger.is_empty() and not capacity.has(cap_key):
                capacity[cap_key] = settle_origin(origin_ledger, first_edge, s.city)
            if ask+fee > bid:
                skip.price += 1
            elif cash[b.payer] < ask+fee:
                skip.funds += 1
            elif held.has(cap_key) or capacity.get(cap_key, 0) < size*unit_ticks:
                skip.capacity += 1
            else:
                options.append({"buy":key,"sell":sell,"src":s.city,"dest":b.city,"purpose":b.purpose,
                    "buy_id":b.id,"sell_id":s.id,"pid":b.pid,"payer":b.payer,"issued":b.issued,
                    "size":size,"path":path,"fee":fee,"ask":ask,"bid":bid,"need":b.open_qty,
                    "score":score(ask,bid,fee,ages[key])})
    return {"orders":allocate(options,capacity,left,cash,unit_ticks,origin_mode),"ages":ages,"candidates":options.size(),"skipped":skip}
