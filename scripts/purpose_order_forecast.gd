extends RefCounted
## Projects demand on copies of local stock and dated receipts. No model is stepped.

const Demand = preload("res://scripts/purpose_order_demand.gd")
const Stock = preload("res://scripts/purpose_stock.gd")
const EPS := Demand.EPSILON
const MAX_QUANTITY := 9007199254740990
const MAX_FORECAST := 366

var distances := {}
var adjacent := {}
var horizon := 90


func configure(map: Dictionary) -> bool:
    var cities: Array = map.cities.keys()
    cities.sort()
    for city in cities:
        distances[city] = {city: 0}
        adjacent[city] = {}
    # Use the same all-origins shortest path construction as land_order_comparison.
    for road in map.routes:
        if road.days <= 0 or road.days >= MAX_FORECAST:
            return false
        distances[road.from][road.to] = mini(distances[road.from].get(road.to, MAX_FORECAST), road.days)
        distances[road.to][road.from] = mini(distances[road.to].get(road.from, MAX_FORECAST), road.days)
        adjacent[road.from][road.to] = true
        adjacent[road.to][road.from] = true
    for via in cities:
        for src in cities:
            if not distances[src].has(via):
                continue
            for dst in distances[via]:
                var days: int = distances[src][via] + distances[via][dst]
                if days < distances[src].get(dst, MAX_QUANTITY):
                    distances[src][dst] = days
    for src in cities:
        for days in distances[src].values():
            horizon = maxi(horizon, days + Demand.POLICY.handling_days + Demand.POLICY.maintenance_days)
    return horizon <= MAX_FORECAST


func sources(stock: Stock, nominal: Dictionary, products: Dictionary) -> Dictionary:
    var offers := {}
    for city in stock.rows:
        for pid in stock.rows[city]:
            var row: Dictionary = stock.rows[city][pid]
            var units := floori(maxf(0.0, row.free - row.protected - row.handoff))
            var n: Dictionary = nominal[city][pid]
            var fresh: bool = products[pid].decay_review == "H"
            var structural: bool = (n.s - n.h - n.i - n.b - n.p) * (2 if fresh else 5) >= 1.0
            if units >= 1 or structural:
                offers.get_or_add(pid, {})[city] = {"units": units, "structural": structural}
    return offers


func source_for(city: String, candidates: Dictionary, size: int, fresh: bool, detail: bool = false) -> Dictionary:
    var result := {"kind": "unknown", "city": "", "lead": 2 if fresh else 5,
        "distance": null, "adjacent_units": 0, "remote_units": 0, "blocked_units": 0,
        "capacity_blocked_units": 0, "reachable_sources": 0}
    if detail:
        result["units_by_source"] = {}
    var structural := ""
    var structural_days := MAX_QUANTITY
    for src in candidates:
        if src == city:
            continue
        var offer: Dictionary = candidates[src]
        if not distances[city].has(src):
            result.blocked_units += offer.units
            continue
        if size > Demand.POLICY.comparison_capacity:
            result.capacity_blocked_units += offer.units
            continue
        var days: int = distances[city][src]
        if offer.units >= 1:
            result.reachable_sources += 1
            if detail:
                result.units_by_source[src] = offer.units
            if adjacent[city].has(src):
                result.adjacent_units += offer.units
            else:
                result.remote_units += offer.units
            if result.kind != "actual" or days < result.distance or (days == result.distance and src < result.city):
                result.merge({"kind": "actual", "city": src, "distance": days}, true)
        if offer.structural and (days < structural_days or (days == structural_days and src < structural)):
            structural = src
            structural_days = days
    if result.kind == "unknown" and not structural.is_empty():
        result.merge({"kind": "structural", "city": structural, "distance": structural_days}, true)
    if result.kind != "unknown":
        result.lead = result.distance + Demand.POLICY.handling_days
    return result


# Beyond tomorrow do not assume any maintenance will succeed. For equipment
# with maintenance, its minimum coefficient and supplement-free rate are safe.
static func supply_floor(production: ProductionSystem, day: int) -> Array:
    var later := {}
    var maintained := {}
    for rule in production._model.maintenance.values():
        maintained[rule.placement] = true
    for id in production._model.base:
        var base: Dictionary = production._model.base[id]
        var factor: float = production.POLICY.minimum_equipment if maintained.has(id) else 1.0
        var row: Dictionary = later.get_or_add(base.city_id, {})
        for pid in base.outputs:
            row[pid] = row.get(pid, 0.0) + base.outputs[pid] * factor * base.self_supply
    return [production.purpose_base_floor(day + 1), later]


static func _calendar(buyers: Dictionary, baseline: bool) -> Dictionary:
    var regular := [{}, {}, {}, {}, {}]
    var dated := {}
    var reasons := {}
    for buyer in buyers:
        reasons[buyer] = {}
        for item in buyers[buyer]:
            var qty: float = item.nominal if baseline else item.qty
            if qty <= 0.0:
                continue
            reasons[buyer][item.reason] = true
            var phases: Array = regular if item.offset == 0 else dated.get_or_add(item.offset, [{}, {}, {}, {}, {}])
            phases[item.stage][buyer] = phases[item.stage].get(buyer, 0.0) + qty
    return {"regular": regular, "dated": dated, "reasons": reasons}


static func _phases(calendar: Dictionary, date: int) -> Array:
    if not calendar.dated.has(date):
        return calendar.regular
    var result: Array = calendar.regular.duplicate(true)
    for stage in range(5):
        for buyer in calendar.dated[date][stage]:
            result[stage][buyer] = result[stage].get(buyer, 0.0) + calendar.dated[date][stage][buyer]
    return result


static func _stock_for_phase(phases: Array, stage: int, assigned: Dictionary, received: Dictionary,
    ranking: String, pool: float) -> Dictionary:
    if pool <= EPS:
        return {}
    var owned := {}
    var unmet := {}
    for later in range(stage, 5):
        for buyer in phases[later]:
            var available: float = owned.get(buyer, assigned.get(buyer, 0.0) + received.get(buyer, 0.0))
            var desired: float = phases[later][buyer]
            owned[buyer] = maxf(0.0, available - desired)
            unmet[buyer] = unmet.get(buyer, 0.0) + maxf(0.0, desired - available)
    return Stock._split(unmet, ranking, pool).amounts


# Reservations arrive at day end; offset eta+1 is the first usable morning.
static func _receipts(reservations: Array, day: int, end: int, buyers: Dictionary) -> Dictionary:
    var result := {}
    for reservation in reservations:
        var buyer: String = reservation.purpose
        if not buyers.has(buyer):
            continue
        var row: Dictionary = result.get_or_add(buyer, {"scheduled": {}, "valid": 0, "late": 0, "outside": 0, "unknown": 0})
        var units: int = reservation.remaining
        if reservation.eta == null:
            row.unknown += units
        elif reservation.eta < day:
            row.late += units
        else:
            row.valid += units
            var offset: int = reservation.eta - day + 1
            if offset > end + 1:
                row.outside += units
            row.scheduled[offset] = row.scheduled.get(offset, 0) + units
    return result


static func project(buyers: Dictionary, ranking: String, physical: Dictionary, supply: Array, reservations: Array,
    day: int, lead: int, window: int, fresh: bool, open: Dictionary, baseline: bool = false, count_lead: bool = false) -> Dictionary:
    var end := lead + window
    var max_day := maxi(end, Demand.POLICY.small_days)
    if lead < 1 or window < 1 or max_day > MAX_FORECAST or day > Demand.MAX_DAY - max_day:
        return {}
    var calendar := _calendar(buyers, baseline)
    var assigned: Dictionary = physical.get("assigned", {}).duplicate()
    var received := {}
    var float_free := maxf(0.0, physical.get("free", 0.0) - physical.get("handoff", 0.0))
    var initial_free := float_free
    var local := 0.0
    var receipts := _receipts(reservations, day, end, buyers)
    var projections := {}
    for buyer in buyers:
        projections[buyer] = {"requested": 0.0, "deficit": 0.0, "lead_deficit": 0.0,
            "assigned": 0.0, "free": 0.0, "local": 0.0, "arrivals": 0.0,
            "first_short": null, "lead_empty": false, "reasons": calendar.reasons[buyer].keys()}
        if count_lead:
            projections[buyer]["lead_requested"] = 0.0
    var small := {}
    var extended := false
    var added := 0.0
    for offset in range(1, max_day + 1):
        for buyer in receipts:
            received[buyer] = received.get(buyer, 0.0) + receipts[buyer].scheduled.get(offset, 0)
        var phases := _phases(calendar, offset)
        for stage in range(5):
            if stage == 2:
                var supply_today: float = supply[0] if offset == 1 else supply[1]
                added += supply_today
                local += supply_today
            if phases[stage].is_empty():
                continue
            var allowances := {}
            if buyers.size() > 1:
                allowances = _stock_for_phase(phases, stage, assigned, received, ranking, float_free + local)
            for buyer in phases[stage]:
                var qty: float = phases[stage][buyer]
                var from_own := minf(qty, assigned.get(buyer, 0.0))
                assigned[buyer] = assigned.get(buyer, 0.0) - from_own
                var from_eta := minf(qty - from_own, received.get(buyer, 0.0))
                received[buyer] = received.get(buyer, 0.0) - from_eta
                var net := maxf(0.0, qty - from_own - from_eta)
                var allowed: float = float_free + local if buyers.size() == 1 else allowances.get(buyer, 0.0)
                var from_free := minf(float_free, minf(net, allowed))
                var from_local := minf(local, minf(net - from_free, maxf(0.0, allowed - from_free)))
                float_free -= from_free
                local -= from_local
                var missing := maxf(0.0, net - from_free - from_local)
                if extended:
                    if small.has(buyer):
                        small[buyer] += missing
                    continue
                var row: Dictionary = projections[buyer]
                row.requested += qty
                row.deficit += missing
                row.assigned += from_own
                row.arrivals += from_eta
                row.free += from_free
                row.local += from_local
                if missing > EPS and row.first_short == null:
                    row.first_short = day + offset
                if offset <= lead:
                    row.lead_deficit += missing
                    if count_lead:
                        row.lead_requested += qty
        if offset == lead:
            for buyer in buyers:
                projections[buyer].lead_empty = float_free + local + assigned.get(buyer, 0.0) + received.get(buyer, 0.0) <= EPS
        if offset == end:
            for buyer in projections:
                var row: Dictionary = projections[buyer]
                var eta: Dictionary = receipts.get(buyer, {})
                var end_receipt: int = eta.get("scheduled", {}).get(end + 1, 0)
                row["end_owned"] = assigned.get(buyer, 0.0) + received.get(buyer, 0.0) + end_receipt
                row["raw"] = maxf(0.0, row.deficit - row.end_owned)
                if not Stock.quantity(row.raw) or row.raw > MAX_QUANTITY:
                    return {}
                row["trigger"] = row.lead_deficit > EPS or (row.lead_empty and row.raw > EPS)
                row["qty"] = floori(row.raw) if row.trigger or open.has(buyer) else 0
                row["small_lot"] = false
                row["small_net"] = null
                row["eta"] = {"valid": eta.get("valid", 0), "late": eta.get("late", 0),
                    "outside": eta.get("outside", 0), "unknown": eta.get("unknown", 0)}
                row["free_opening"] = initial_free
                row["local_total"] = added
                if not fresh and row.raw > EPS and row.raw < 1.0 and (row.trigger or open.has(buyer)) \
                        and physical.get("assigned", {}).get(buyer, 0.0) + row.eta.valid < 1.0 \
                        and end <= Demand.POLICY.small_days:
                    small[buyer] = row.deficit
            if small.is_empty():
                break
            extended = true
    for buyer in small:
        var row: Dictionary = projections[buyer]
        var end_receipt: int = receipts.get(buyer, {}).get("scheduled", {}).get(max_day + 1, 0)
        row.small_net = maxf(0.0, small[buyer] - assigned.get(buyer, 0.0) - received.get(buyer, 0.0) - end_receipt)
        if row.small_net >= 1.0 - EPS:
            row.qty = 1
            row.small_lot = true
    return projections
