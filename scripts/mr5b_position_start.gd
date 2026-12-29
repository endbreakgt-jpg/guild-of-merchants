extends RefCounted
const Policy = preload("res://scripts/mr5b_policy.gd")


static func net(row: Dictionary) -> float:
    return row.s - (row.i + row.h + row.b + row.p)


static func higher(a: Dictionary, b: Dictionary) -> bool:
    for key in ["unused", "pairs", "products", "degree", "fallback"]:
        if a[key] != b[key]:
            return a[key] > b[key]
    return a.city < b.city


static func select_starts(areas: Dictionary, adj: Dictionary, nominal: Dictionary) -> Dictionary:
    var ids := areas.keys()
    ids.sort()
    var starts := {}
    var scores := {}
    for id in ids:
        var area: Dictionary = areas[id]
        var candidates := []
        for city in area:
            if area[city] >= 3:
                continue
            var degree := 0
            var pairs := 0
            var products := {}
            for dst in adj[city]:
                if not Policy.allowed(area, city, dst):
                    continue
                degree += 1
                for pid in nominal[city]:
                    if net(nominal[city][pid]) > 0 and net(nominal[dst][pid]) < 0:
                        pairs += 1
                        products[pid] = true
            var unused := not starts.values().has(city)
            var fallback: bool = unused and pairs == 0 and city == Policy.HOMES[id]
            candidates.append({"city": city, "unused": int(unused), "pairs": pairs,
                "products": products.size(), "degree": degree, "fallback": int(fallback)})
        candidates.sort_custom(higher)
        var best: Dictionary = candidates[0]
        if best.pairs == 0:
            for row in candidates:
                if row.fallback == 1:
                    best = row
        starts[id] = best.city
        scores[id] = {"rows": candidates, "duplicate_core_exhausted": best.unused == 0}
    return {"starts": starts, "scores": scores}
