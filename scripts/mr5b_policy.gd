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
