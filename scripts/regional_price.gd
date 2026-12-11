extends RefCounted

const Routes := preload("res://scripts/regional_price_routes.gd")
const MODE := "regional_price_v1"
const SCHEMA := 5
const EPSILON := Routes.EPSILON

var _routes: Routes
var _rows := {}
var _references := {}
var _fingerprint := ""


func configure(cities: Dictionary, roads: Array, costs: Dictionary, products: Dictionary,
    nominal: Dictionary, closed: Array = []) -> bool:
    var routes := Routes.new()
    if not routes.configure(cities, roads, costs, closed) or products.is_empty():
        return false
    var city_ids := cities.keys()
    city_ids.sort()
    var product_ids := products.keys()
    product_ids.sort()
    var rows := {}
    var refs := {}
    for city in city_ids:
        if not nominal.get(city) is Dictionary:
            return false
        rows[city] = {}
        refs[city] = {}
    for pid in product_ids:
        var product: Variant = products[pid]
        if not product is Dictionary or not Routes.finite_amount(product.get("base"), EPSILON) \
                or not Routes.finite_amount(product.get("size"), EPSILON):
            return false
        var supply := []
        var shortage := []
        for city in city_ids:
            var n: Variant = nominal[city].get(pid)
            if not n is Dictionary:
                return false
            for field in ["s", "h", "i", "b", "p"]:
                if not Routes.finite_amount(n.get(field)):
                    return false
            var demand: float = n.h + n.i + n.b + n.p
            if not is_finite(demand):
                return false
            var residual_supply := maxf(0.0, n.s - demand)
            var residual_need := maxf(0.0, demand - n.s)
            var inactive: bool = n.s == 0.0 and demand == 0.0
            var row := {"base": product.base, "regional": null if inactive else product.base, "supply": n.s,
                "demand": demand, "net_supply": residual_supply, "net_need": residual_need,
                "remaining_supply": residual_supply, "remaining_need": residual_need,
                "allocated": 0.0, "coverage": null, "reason": "inactive" if inactive else "local", "sources": []}
            rows[city][pid] = row
            if residual_supply > EPSILON:
                supply.append(city)
            if residual_need > EPSILON:
                shortage.append(city)
        var candidates := []
        for dest in shortage:
            var row: Dictionary = rows[dest][pid]
            row.regional = null
            if supply.is_empty():
                row.reason = "no_structural_supply"
            elif product.size > Routes.CAPACITY * Routes.LOAD_FACTOR:
                row.reason = "capacity_unsupported"
            else:
                row.reason = "unreachable"
                for origin in supply:
                    var offer := routes.procure(origin, dest, product.base, product.size)
                    if not offer.is_empty():
                        row.reason = "supply_allocated_elsewhere"
                        candidates.append({"origin": origin, "dest": dest, "offer": offer})
        candidates.sort_custom(_cheaper)
        for candidate in candidates:
            var origin: Dictionary = rows[candidate.origin][pid]
            var dest: Dictionary = rows[candidate.dest][pid]
            var qty := minf(origin.remaining_supply, dest.remaining_need)
            if qty <= EPSILON:
                continue
            origin.remaining_supply -= qty
            dest.remaining_need -= qty
            dest.allocated += qty
            var allocation: Dictionary = candidate.offer
            allocation.merge({"origin": candidate.origin, "quantity": qty,
                "freshness_review": product.get("decay_review") == "H" and allocation.days > 2})
            dest.sources.append(allocation)
        for city in city_ids:
            var row: Dictionary = rows[city][pid]
            if row.net_need > EPSILON:
                row.coverage = row.allocated / row.net_need
            if row.allocated > 0.0:
                var value := 0.0
                for allocation in row.sources:
                    value += allocation.quantity * allocation.price
                row.regional = value / row.allocated
                row.reason = "allocated" if row.remaining_need <= EPSILON else "partially_allocated"
                if not Routes.finite_amount(row.regional, EPSILON):
                    return false
            row["reference_fallback"] = row.regional == null
            row["reference"] = row.base if row.reference_fallback else row.regional
            refs[city][pid] = row.reference
    _routes = routes
    _rows = rows
    _references = refs
    _fingerprint = JSON.stringify([MODE, routes.fingerprint(), products, nominal, rows], "", true, true).sha256_text()
    return true


func fingerprint() -> String:
    return _fingerprint


func structure() -> Dictionary:
    return _rows.duplicate(true)


func row(city: String, pid: String) -> Dictionary:
    return _rows.get(city, {}).get(pid, {}).duplicate(true)


func quote_basis(city: String, pid: String) -> Dictionary:
    var basis: Dictionary = _rows.get(city, {}).get(pid, {})
    if basis.is_empty():
        return {}
    return {"reference": basis.reference, "reference_fallback": basis.reference_fallback, "supply": basis.supply}


func reference_map() -> Dictionary:
    return _references.duplicate(true)


func market_references(markets: Dictionary) -> Dictionary:
    var prices := {}
    for city in markets:
        prices[city] = {}
        for pid in markets[city]:
            prices[city][pid] = _references[city][pid]
    return prices


static func _cheaper(a: Dictionary, b: Dictionary) -> bool:
    var ap := snappedf(a.offer.price, EPSILON)
    var bp := snappedf(b.offer.price, EPSILON)
    if ap != bp:
        return ap < bp
    if a.offer.days != b.offer.days:
        return a.offer.days < b.offer.days
    if a.origin != b.origin:
        return a.origin < b.origin
    return a.dest < b.dest
