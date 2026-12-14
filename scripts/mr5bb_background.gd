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
