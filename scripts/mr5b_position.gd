extends RefCounted
const Policy = preload("res://scripts/mr5b_policy.gd")


# After leaving X, its local report becomes a dated visit too.
static func usable(report: Dictionary, day: int, eta: int) -> bool:
    return report.source in ["weekly", "visit", "local"] and report.observed != null \
        and report.received != null and report.observed <= report.received \
        and report.received <= day and eta - report.observed < 14


static func better(a: Dictionary, b: Dictionary) -> bool:
    if a.net * b.days != b.net * a.days:
        return a.net * b.days > b.net * a.days
    if a.observed != b.observed:
        return a.observed > b.observed
    if a.options != b.options:
        return a.options > b.options
    if a.y != b.y:
        return a.y < b.y
    return a.z < b.z


static func estimate(data: Dictionary, empty: Dictionary, y: String, z: String, observed: int) -> Dictionary:
    var plan := Policy.choose(data)
    if plan.reason != "loaded":
        return {"excluded": plan.excluded}
    var units := 0
    var reward := 0.0
    var fares: Array = data.neighbors[z].fares
    for line in plan.cart:
        units += line.quantity * line.size
        reward += 3.0 + 0.25 * line.quantity * line.size * fares[0].days
    var fare: Dictionary = fares[units]
    var net: float = reward - (empty.total + fare.total)
    if net <= 0:
        return {"excluded": {"loss": 1}}
    return {"y": y, "z": z, "net": net, "days": empty.days + fare.days,
        "observed": observed, "reward": reward, "empty": empty, "loaded": fare, "cart": plan.cart}


static func evaluate(m, id: String, data: Dictionary) -> Dictionary:
    var actor: Dictionary = m._actor(id)
    var day: int = m.w.day
    var reader = m.npc_intel[id]
    var stats := {"paths": 0, "known": 0, "missing": 0, "excluded": {}, "best": {}}
    var winners := []
    for y in data.neighbors:
        var origin: Dictionary = data.neighbors[y]
        if not origin.core:
            continue
        var empty: Dictionary = origin.fares[0]
        var eta: int = day + empty.days
        var choices := []
        var sizes := {}
        var fresh := {}
        for row in origin.rows.values():
            sizes[row.pid] = m.w.products[row.pid].size
            fresh[row.pid] = m.core._purpose_orders._demand.fresh(row.pid)
        for z in m.neighbors(y):
            var base: Dictionary = m.route(y, z, 0, id)
            if base.is_empty():
                continue
            stats.paths += 1
            var report: Dictionary = reader.known(m.w, actor, z)
            if not usable(origin, day, eta) or not usable(report, day, eta + base.days):
                stats.missing += 1
                continue
            stats.known += 1
            var fares := [base]
            for units in range(1, data.cap + 1):
                fares.append(m.route(y, z, units, id))
            report.merge({"fares": fares, "gap": 0, "core": false})
            var quote := estimate({"local": origin.rows, "neighbors": {z: report},
                "cap": data.cap, "cash": data.cash - empty.total, "sizes": sizes,
                "fresh": fresh, "guard": true, "outer": false}, empty, y, z,
                mini(origin.observed, report.observed))
            if quote.has("excluded"):
                var reason := "no_match"
                for key in ["cash", "loss", "capacity", "price", "reward"]:
                    if quote.excluded.has(key):
                        reason = key
                        break
                stats.excluded[reason] = stats.excluded.get(reason, 0) + 1
            else:
                choices.append(quote)
        for choice in choices:
            choice["options"] = choices.size()
        if not choices.is_empty():
            choices.sort_custom(better)
            winners.append(choices[0])
    if not winners.is_empty():
        winners.sort_custom(better)
        stats.best = winners[0]
    return stats
