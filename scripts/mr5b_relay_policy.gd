extends RefCounted
## Pure policy. Only received market rows and transport coordination are inputs.
const Relay = preload("res://scripts/mr5b_relay.gd")
const Carrier = preload("res://scripts/mr5b_policy.gd")


static func count(stats: Dictionary, reason: String) -> void:
    stats[reason] = stats.get(reason,0)+1


static func paths(graph: Dictionary, path: Array, remaining: int) -> Array:
    var result := []
    if remaining <= 0:
        return result
    var neighbors: Array = graph.get(path.back(),{}).keys()
    neighbors.sort()
    for city in neighbors:
        if city in path:
            continue
        var next := path + [city]
        result.append(next)
        result.append_array(paths(graph,next,remaining-1))
    return result


static func duration(graph: Dictionary, path: Array) -> int:
    var days := 0
    for i in range(path.size()-1):
        days += graph[path[i]][path[i+1]].days
    return days


# Positive edge lengths; settle each city once. Stable path order breaks ties.
static func reposition(graph: Dictionary, start: String, hub: String) -> Array:
    var queue := [{"path":[start],"days":0,"tie":start}]
    var visited := {}
    while not queue.is_empty():
        queue.sort_custom(func(a,b): return a.days < b.days or (a.days == b.days and a.tie < b.tie))
        var item: Dictionary = queue.pop_front()
        var city: String = item.path.back()
        if visited.has(city):
            continue
        if city == hub:
            return item.path
        visited[city] = true
        for dest in graph.get(city,{}):
            if not visited.has(dest):
                queue.append({"path":item.path+[dest],"days":item.days+graph[city][dest].days,
                    "tie":item.tie+"/"+dest})
    return []


static func higher(a: Dictionary,b: Dictionary) -> bool:
    if a.score != b.score:
        return a.score > b.score
    if a.eta != b.eta:
        return a.eta < b.eta
    if a.storage_days != b.storage_days:
        return a.storage_days < b.storage_days
    if a.reposition_days != b.reposition_days:
        return a.reposition_days < b.reposition_days
    return a.tie < b.tie


# The route tax is linear in load. Both snapshots use the driver's actual privileges.
static func cost(graph: Dictionary,path: Array,units: int) -> float:
    var total := 0.0
    for i in range(path.size()-1):
        var edge: Dictionary = graph[path[i]][path[i+1]]
        total += edge.travel + units*edge.unit_tax + edge.toll
    return total


static func choose(data: Dictionary) -> Dictionary:
    var stats := {}
    var candidates := []
    var supply := {}
    for key in data.local.rows:
        var sell: Dictionary = data.local.rows[key]
        if sell.side == "sell" and sell.purpose == "free" and sell.registered and sell.qty > 0 and data.sizes.has(sell.pid):
            supply[sell.pid] = key
    var demand := {}
    for city in data.reports:
        var report: Dictionary = data.reports[city]
        if report.rows.is_empty() or not report.source in ["visit","weekly"] or report.observed == null or report.received == null \
                or report.observed > report.received or report.received > data.day or data.day-report.observed >= 14:
            count(stats,"unknown_or_empty")
            continue
        for key in report.rows:
            var buy: Dictionary = report.rows[key]
            if buy.side == "buy" and buy.registered and buy.qty > 0 and buy.id > 0 \
                    and buy.issued <= report.observed and supply.has(buy.pid):
                demand.get_or_add(city,[]).append(key)
    if demand.is_empty():
        return {"candidates":candidates,"counts":stats}
    var first: Dictionary = data.actors[data.first]
    for left in paths(first.graph,[data.src],4):
        var hub: String = left.back()
        if not data.depots.has(hub):
            count(stats,"warehouse")
            continue
        var depot: Dictionary = data.depots[hub]
        var first_days := duration(first.graph,left)
        for other in data.actors:
            if other == data.first:
                continue
            var peer: Dictionary = data.actors[other]
            var empty := reposition(peer.graph,peer.city,hub)
            if empty.is_empty():
                count(stats,"reposition_route")
                continue
            var rd := duration(peer.graph,empty)
            if rd > first_days+5:
                count(stats,"reposition_late")
                continue
            for right in paths(peer.graph,left,6-left.size()):
                var dst: String = right.back()
                if not demand.has(dst) or dst in data.adjacent:
                    continue
                var second_days := duration(peer.graph,right.slice(left.size()-1))
                var elapsed := maxi(first_days,rd)+second_days
                for key in demand[dst]:
                    var report: Dictionary = data.reports[dst]
                    var buy: Dictionary = report.rows[key]
                    var sell_key: String = supply[buy.pid]
                    var sell: Dictionary = data.local.rows[sell_key]
                    var size: int = data.sizes[buy.pid]
                    var ceiling := mini(mini(buy.qty,sell.qty),floori(float(mini(depot.free,mini(first.cap,peer.cap)))/size))
                    if ceiling < 1:
                        count(stats,"capacity")
                        continue
                    for origin in ["buy","sell"]:
                        var chosen := 0
                        var reason := "terms"
                        for n in range(ceiling,0,-1):
                            var price := Relay.terms(origin,n,size,sell.price,buy.price,[first_days,second_days],depot.rate)
                            if data.get("mode","off")!="off" and price.ok:
                                var travel := [cost(first.graph,left,n*size),
                                    cost(peer.graph,right.slice(left.size()-1),n*size)+cost(peer.graph,empty,0)]
                                price = preload("res://scripts/mr5b_profit_policy.gd").quote(data.mode,origin,price,buy.price*n,travel,[first_days,second_days],rd)
                                reason = price.get("reason","terms")
                            if price.ok:
                                chosen = n
                                break
                        if chosen == 0:
                            count(stats,reason)
                            continue
                        var request := {"first":data.first,"second":other,"hub":hub,"path":right,
                            "reposition":empty,"buy":key,"sell":sell_key,"quantity":chosen,"origin":origin}
                        var tie := JSON.stringify([data.src,dst,hub,buy.pid,buy.id,sell.id,data.first,other,right,origin])
                        candidates.append({"request":request,"buy_id":buy.id,"sell_id":sell.id,
                            "buy_day":buy.issued,"sell_day":sell.issued,"ask":sell.price,"bid":buy.price,
                            "source":report.source,"observed":report.observed,"received":report.received,
                            "eta":data.day+elapsed,"storage_days":maxi(0,rd-first_days),"reposition_days":rd,
                            "score":Carrier.weight(chosen,maxi(0,report.observed-buy.issued),
                                buy.purpose=="household" or buy.purpose.begins_with("industry:"),elapsed),"tie":tie})
    candidates.sort_custom(higher)
    return {"candidates":candidates,"counts":stats}


# Observation/coordination adapter. No third-party balances or live remote book in data.
static func payload(m,id: String) -> Dictionary:
    var a: Dictionary = m._actor(id)
    var reader = m.npc_intel[id]
    var local: Dictionary = reader.known(m.w,a,a.city)
    var sizes := {}
    for row in local.rows.values():
        if m.w.products[row.pid].decay_review == "-":
            sizes[row.pid] = m.w.products[row.pid].size
    var reports := {}
    for city in m.w.cities:
        if city != a.city and not city in m.w.adj[a.city]:
            reports[city] = reader.known(m.w,a,city)
    var actors := {}
    for actor in m.areas:
        if actor != id and not m.auto_partner(actor):
            continue
        var peer: Dictionary = m._actor(actor)
        var graph := {}
        for city in m.areas[actor]:
            for dst in m.neighbors(city):
                var fare: Dictionary = m.route(city,dst,0,actor)
                if not fare.is_empty():
                    if m.profit_mode!="off":
                        fare["unit_tax"] = m.route(city,dst,1,actor).tax
                    graph.get_or_add(city,{})[dst] = fare
        actors[actor] = {"city":peer.city,"cap":peer.cap,"graph":graph}
    var depots := {}
    for city in m.relay._depots:
        depots[city] = {"free":m.relay.capacity(city).free,"rate":m.relay._depots[city].rate}
    return {"mode":m.profit_mode,"day":m.w.day,"first":id,"src":a.city,"local":local,"sizes":sizes,"reports":reports,
        "actors":actors,"depots":depots,"adjacent":m.w.adj[a.city].duplicate()}
