extends RefCounted
## Only detached public reports, geography and own fares enter choose().
const HOMES := {"NPC01":"RE0001", "NPC03":"RE0009", "NPC05":"RE0016",
    "NPC07":"RE0020", "NPC08":"RE0023", "NPC09":"RE0012"}


static func areas(adj: Dictionary) -> Dictionary:
    var result := {}
    for id in HOMES:
        var distances := {}
        var layer := [HOMES[id]]
        for depth in 4:
            var following := []
            for c in layer:
                if distances.has(c):
                    continue
                distances[c] = depth
                following.append_array(adj[c])
            layer = following
        result[id] = distances
    return result


static func allowed(area: Dictionary, src: String, dst: String) -> bool:
    return area.has(src) and area.has(dst) and (area[src] < 3 or area[dst] < 3)


static func terms(n: int, size: int, days: int, ask: float, bid: float,
        buyer := INF, seller := INF, buy_rank := 1, sell_rank := 1) -> Dictionary:
    if size < 1 or days < 1 or minf(ask, bid) <= 0 or not is_finite(ask + bid):
        return {}
    for q in range(n, 0, -1):
        var g := ask * q
        var r := 3.0 + 0.25 * q * size * days
        if g > buyer or g > bid * q:
            continue
        var buy := g + r <= minf(buyer, bid * q)
        var sell := g > r and r <= seller
        if not buy and not sell:
            continue
        if buy and sell and (seller - r) / maxf(1, sell_rank) > (buyer - g - r) / maxf(1, buy_rank):
            buy = false
        return {"quantity": q, "goods": g, "reward": r, "origin": "buy" if buy else "sell"}
    return {}


static func weight(n: int, age: int, urgent: bool, days: int) -> float:
    return n * (1.0 + 0.25 * mini(age, 14) / 14 + 0.25 * int(urgent)) / days


static func higher(a: Dictionary, b: Dictionary) -> bool:
    return a.score > b.score or (a.score == b.score and a.tie < b.tie)


static func choose(data: Dictionary) -> Dictionary:
    var trips := []
    var empty := []
    var rejected := {}
    var supply := {}
    for key in data.local:
        var item: Dictionary = data.local[key]
        if item.side == "sell" and item.registered and item.purpose == "free":
            supply[item.pid] = key
    for dst in data.neighbors:
        var report: Dictionary = data.neighbors[dst]
        var days: int = report.fares[0].days
        var lines := []
        var opportunity := false
        if report.rows.is_empty():
            rejected["unknown_or_empty"] = rejected.get("unknown_or_empty", 0) + 1
        for key in report.rows:
            var buy: Dictionary = report.rows[key]
            if buy.side != "buy":
                continue
            var p: String = buy.pid
            if not supply.has(p):
                continue
            var sell: Dictionary = data.local[supply[p]]
            var size: int = data.sizes[p]
            var n := mini(mini(sell.qty, buy.qty), floori(float(data.cap) / size))
            var estimate := terms(n, size, days, sell.price, buy.price)
            if estimate.is_empty():
                var reason := "capacity" if n < 1 else ("price" if sell.price > buy.price else "reward")
                rejected[reason] = rejected.get(reason, 0) + 1
                continue
            opportunity = true
            var age: int = report.observed - buy.issued
            var urgent: bool = data.fresh[p] or buy.purpose == "household" or buy.purpose.begins_with("industry:")
            lines.append({"pid": p, "size": size, "buy": key, "sell": supply[p], "purpose": buy.purpose,
                "buy_id": buy.id, "sell_id": sell.id, "ask": sell.price, "bid": buy.price,
                "buy_day": buy.issued, "sell_day": sell.issued, "quantity": estimate.quantity,
                "score": weight(estimate.quantity, age, urgent, days), "tie": p + "/" + key + "/" + str(buy.id)})
        lines.sort_custom(higher)
        var cart := []
        var used := {}
        var load_used := 0
        var reward := 0.0
        var score := 0.0
        for line in lines:
            if used.has(line.pid):
                continue
            var limit := floori(float(data.cap - load_used) / line.size)
            var quote := terms(mini(limit, line.quantity), line.size, days, line.ask, line.bid)
            if quote.is_empty():
                rejected["capacity"] = rejected.get("capacity", 0) + 1
                continue
            used[line.pid] = true
            load_used += quote.quantity * line.size
            reward += quote.reward
            score += line.score * quote.quantity / line.quantity
            line.quantity = quote.quantity
            cart.append(line)
        var gap: int = report.gap
        if not cart.is_empty():
            var cost: float = report.fares[load_used].total
            if data.get("guard",false) and reward < cost:
                rejected["loss"] = rejected.get("loss",0)+1
                opportunity = false
            elif cost <= data.cash:
                score *= 1.0 + 0.5 * clampf((reward - cost) / maxf(1, maxf(reward, cost)), -1, 1)
                score *= 1.2 if report.core else 1.0
                score *= 1.0 + 0.2 * mini(gap, 14) / 14
                trips.append({"dest": dst, "cart": cart, "score": score, "tie": dst, "reason": "loaded"})
            else:
                rejected["cash"] = rejected.get("cash", 0) + 1
                if data.get("guard",false):
                    opportunity = false
        if report.core and (data.outer or gap >= 7 or opportunity) and report.fares[0].total <= data.cash:
            empty.append({"dest": dst, "cart": [], "score": int(opportunity) * 1000 + gap, "tie": dst,
                "reason": "return" if data.outer else "explore"})
    if data.get("guard",false) and not trips.is_empty():
        trips.sort_custom(higher)
        var best: Dictionary = trips.pop_front()
        best["alternatives"] = trips
        best["excluded"] = rejected
        return best
    if trips.is_empty():
        trips = empty
    trips.sort_custom(higher)
    var result: Dictionary = {"reason":"wait"} if trips.is_empty() else trips[0]
    result["excluded"] = rejected
    return result
