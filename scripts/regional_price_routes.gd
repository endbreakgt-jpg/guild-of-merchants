extends RefCounted

const CAPACITY := 30.0
const LOAD_FACTOR := 0.75
const SERVICE_PER_DAY := 0.5
const SERVICE_PER_PRODUCT := 0.02
const EPSILON := 1e-10
const DEFAULT_COSTS := {"travel_per_day": 2.0, "tax_per_capacity": 0.05, "pay_toll": true,
    "sale_tax": 0.03, "rank_tax_k": 0.02, "rank_multipliers": [
        0.0, 0.85, 0.90, 0.95, 1.0, 1.05, 1.10, 1.15, 1.20, 1.25, 1.30]}

var _locations: Dictionary
var _roads: Dictionary
var _costs: Dictionary
var _fingerprint := ""
var _standard: Dictionary


static func finite_amount(value: Variant, minimum: float = 0.0) -> bool:
    return (value is int or value is float) and is_finite(float(value)) and value >= minimum


func configure(cities: Dictionary, roads: Array, costs: Dictionary, closed_ids: Array = []) -> bool:
    if costs.keys().size() != DEFAULT_COSTS.size() or not costs.get("pay_toll") is bool:
        return false
    for key in ["travel_per_day", "tax_per_capacity", "sale_tax", "rank_tax_k"]:
        if not finite_amount(costs.get(key)) or costs[key] > 1e6:
            return false
    if costs.travel_per_day <= 0.0:
        return false
    var multipliers: Variant = costs.get("rank_multipliers")
    if not multipliers is Array or multipliers.size() != 11 or not finite_amount(multipliers[0]):
        return false
    for index in range(1, 11):
        if not finite_amount(multipliers[index], EPSILON) or multipliers[index] > 1e6:
            return false
    var locations := {}
    var bylane := {}
    for city in cities:
        if not city is String or city.is_empty() or not cities[city] is Dictionary:
            return false
        var rank: Variant = cities[city].get("legacy_rank", cities[city].get("rank"))
        var province: Variant = cities[city].get("province")
        if not rank is int or rank < 1 or rank > 10 or not province is String:
            return false
        locations[city] = {"rank": rank, "province": province}
    if locations.is_empty():
        return false
    for row in roads:
        if not row is Dictionary:
            return false
        var id: Variant = row.get("route_id")
        if not id is String or id.is_empty() or bylane.has(id):
            return false
        var origin: Variant = row.get("from")
        var dest: Variant = row.get("to")
        var days: Variant = row.get("days")
        var toll: Variant = row.get("toll")
        if origin == dest or not locations.has(origin) or not locations.has(dest):
            return false
        if not days is int or days <= 0 or days > 1000000 or not finite_amount(toll) or toll > 1e6:
            return false
        bylane[id] = {"from": origin, "to": dest, "days": days, "toll": toll, "route_id": id}
    var closed := closed_ids.duplicate()
    for id in closed:
        if not bylane.has(id) or closed.count(id) != 1:
            return false
    closed.sort()
    var signature := JSON.stringify([locations, bylane, closed, costs,
        CAPACITY, LOAD_FACTOR, SERVICE_PER_DAY, SERVICE_PER_PRODUCT], "", true, true).sha256_text()
    if signature == _fingerprint:
        return true
    for id in closed:
        bylane.erase(id)
    _locations = locations
    _roads = bylane
    _costs = costs.duplicate(true)
    _standard = _paths(CAPACITY * LOAD_FACTOR, {}, SERVICE_PER_DAY)
    _fingerprint = signature
    return true


func fingerprint() -> String:
    return _fingerprint


func sale_tax(city: String) -> float:
    var rank: int = _locations[city].rank
    return clampf(clampf(_costs.sale_tax, 0.0, 0.5) * (1.0 + _costs.rank_tax_k * (rank - 5)), 0.0, 0.5)


func tax_privileges(definitions: Dictionary, holdings: Dictionary) -> Dictionary:
    var result := {}
    for id in holdings:
        if not finite_amount(holdings[id], 1.0) or not definitions.get(id) is Dictionary:
            continue
        var item: Dictionary = definitions[id]
        var factor: Variant = item.get("effect_value")
        if factor is String and factor.is_valid_float():
            factor = float(factor)
        if item.get("effect_type") != "travel_tax_mult" or not finite_amount(factor, EPSILON) or factor > 1.0:
            continue
        var target: Variant = item.get("effect_target", "")
        for city in _locations:
            if target in ["", city, _locations[city].province]:
                result[city] = minf(result.get(city, 1.0), factor)
    return result


func edge_cost(id: String, origin: String, used: float, tax_factor: float = 1.0) -> Dictionary:
    if not _roads.has(id) or not finite_amount(used) or not finite_amount(tax_factor, EPSILON) or tax_factor > 1.0:
        return {}
    var road: Dictionary = _roads[id]
    if not origin in [road.from, road.to]:
        return {}
    var dest: String = road.to if origin == road.from else road.from
    var rank_mult: float = _costs.rank_multipliers[_locations[dest].rank]
    var travel: float = _costs.travel_per_day * road.days * rank_mult
    var tax: float = _costs.tax_per_capacity * used * rank_mult * tax_factor
    var toll: float = float(road.toll) if _costs.pay_toll else 0.0
    var total := travel + tax + toll
    if not is_finite(total):
        return {}
    return {"days": road.days, "travel": travel, "tax": tax, "toll": toll, "total": total,
        "dest": dest, "rank_mult": rank_mult, "tax_mult": tax_factor}


func standard_path(origin: String, dest: String) -> Dictionary:
    return _standard.get(origin, {}).get(dest, {}).duplicate(true)


func actual_paths(used: float, capacity: float, taxes: Dictionary = {}) -> Dictionary:
    if not finite_amount(used) or not finite_amount(capacity, EPSILON) or used > capacity:
        return {}
    for city in taxes:
        if not _locations.has(city) or not finite_amount(taxes[city], EPSILON) or taxes[city] > 1.0:
            return {}
    return _paths(used, taxes, 0.0)


func procure(origin: String, dest: String, base: float, size: float) -> Dictionary:
    if not finite_amount(base, EPSILON) or not finite_amount(size, EPSILON) or size > CAPACITY:
        return {}
    if origin == dest:
        return {"price": base, "base": base, "days": 0} if _locations.has(origin) else {}
    var path := standard_path(origin, dest)
    if path.is_empty():
        return {}
    var used := CAPACITY * LOAD_FACTOR
    if size > used:
        # The existing catalog fits the standard load. Larger single units need a separate path policy.
        return {}
    var ratio := size / used
    var travel: float = path.travel * ratio
    var tax: float = path.tax * ratio
    var toll: float = path.toll * ratio
    var freight := travel + tax + toll
    var handling: float = SERVICE_PER_DAY * path.days * ratio + SERVICE_PER_PRODUCT * base
    var rate := sale_tax(dest)
    var price := (base + freight + handling) / (1.0 - rate)
    if not finite_amount(price, EPSILON):
        return {}
    return {"base": base, "price": price, "travel": travel, "tax": tax, "toll": toll, "freight": freight,
        "service": handling, "sale_tax_rate": rate, "sale_tax": price * rate, "days": path.days,
        "routes": path.routes, "cities": path.cities}


func _paths(used: float, taxes: Dictionary, service: float) -> Dictionary:
    var graph := {}
    var ids := _locations.keys()
    ids.sort()
    for city in ids:
        graph[city] = []
    for id in _roads:
        var row: Dictionary = _roads[id]
        for city in [row.from, row.to]:
            var dest: String = row.to if city == row.from else row.from
            var edge := edge_cost(id, city, used, taxes.get(dest, 1.0))
            if edge.is_empty():
                return {}
            edge["id"] = id
            graph[city].append(edge)
    var paths := {}
    for origin in ids:
        var settled := {}
        var pending := {origin: {"travel": 0.0, "tax": 0.0, "toll": 0.0,
            "raw_total": 0.0, "cost": 0.0, "days": 0, "routes": [], "cities": [origin], "tie": ""}}
        while not pending.is_empty():
            var city := ""
            for candidate in pending:
                if city.is_empty() or _less(pending[candidate], pending[city]):
                    city = candidate
            var path: Dictionary = pending[city]
            settled[city] = path
            pending.erase(city)
            for edge in graph[city]:
                if settled.has(edge.dest):
                    continue
                var days: int = path.days + edge.days
                var total: float = path.raw_total + edge.total
                var next := {"travel": path.travel + edge.travel, "tax": path.tax + edge.tax,
                    "toll": path.toll + edge.toll, "raw_total": total, "cost": total + days * service,
                    "days": days, "routes": path.routes + [edge.id], "cities": path.cities + [edge.dest],
                    "tie": path.tie + "/" + edge.id + "/" + edge.dest}
                if not pending.has(edge.dest) or _less(next, pending[edge.dest]):
                    pending[edge.dest] = next
        paths[origin] = settled
    return paths


static func _less(a: Dictionary, b: Dictionary) -> bool:
    if absf(a.cost - b.cost) > EPSILON:
        return a.cost < b.cost
    if a.days != b.days:
        return a.days < b.days
    return a.tie < b.tie
