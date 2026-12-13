extends RefCounted
## Pure ranking over public snapshots, geography and own cargo. No World reference.

static func sales(data: Dictionary) -> Array:
    var keys := []
    for key in data.local:
        var row: Dictionary = data.local[key]
        if row.side == "buy" and data.cargo.has(row.pid):
            keys.append(key)
    keys.sort_custom(func(a, b):
        var delta: float = data.local[a].price - data.local[b].price
        return delta > 0 or (delta == 0 and a < b))
    return keys


static func candidate(data: Dictionary, dest: String) -> Dictionary:
    var info: Dictionary = data.neighbors[dest]
    var bids := {}
    var keys: Array = info.rows.keys()
    keys.sort()
    for key in keys:
        var row: Dictionary = info.rows[key]
        if row.side == "buy" and (not bids.has(row.pid) or bids[row.pid].price < row.price):
            bids[row.pid] = row.merged({"key": key})
    var gain := 0.0
    for pid in data.cargo:
        if bids.has(pid):
            var sold := mini(data.cargo[pid], bids[pid].qty)
            gain += sold * bids[pid].price * (1.0 - info.tax)
            bids[pid].qty -= sold
    var items := []
    for key in data.local:
        var ask: Dictionary = data.local[key]
        if ask.side != "sell" or not bids.has(ask.pid):
            continue
        var bid: Dictionary = bids[ask.pid]
        var profit: float = bid.price * (1.0 - info.tax) - ask.price
        var size: int = data.sizes[ask.pid]
        if profit > 0 and bid.qty > 0:
            items.append({"key": key, "target": bid.key, "max": mini(ask.qty, bid.qty),
                "price": ask.price, "size": size, "profit": profit, "unit": profit / size, "bid": bid.price})
    items.sort_custom(func(a, b): return a.unit > b.unit or (a.unit == b.unit and a.key < b.key))
    var used: int = data.used
    var cash: float = data.cash
    var cart := []
    for item in items:
        var n := mini(item.max, floori(float(data.cap - used) / item.size))
        while n > 0 and cash < n * item.price + info.fares[used + n * item.size] + info.back:
            n -= 1
        if n > 0:
            used += n * item.size
            cash -= n * item.price
            gain += n * item.profit
            cart.append(item.merged({"count": n}))
            if cart.size() == 3:
                break
    return {"dest": dest, "cart": cart, "score": (gain - info.fares[used] - info.back) / (2 * info.days),
        "source": [info.source, info.observed, info.received], "reason": "profit"}


static func choose(data: Dictionary) -> Dictionary:
    var best := {}
    var explore := ""
    var affordable := false
    var cities: Array = data.neighbors.keys()
    cities.sort()
    for dest in cities:
        var info: Dictionary = data.neighbors[dest]
        if info.fares[data.used] > data.cash:
            continue
        affordable = true
        var option := candidate(data, dest)
        if option.score > 0 and (best.is_empty() or option.score > best.score):
            best = option
        if data.day - info.visited >= 3 and (explore.is_empty() or info.visited < data.neighbors[explore].visited):
            explore = dest
    if not best.is_empty():
        return best
    if explore.is_empty():
        return {"reason": "wait" if affordable else "immobile"}
    var info: Dictionary = data.neighbors[explore]
    return {"dest": explore, "cart": [], "score": 0.0, "reason": "explore",
        "source": [info.source, info.observed, info.received]}
