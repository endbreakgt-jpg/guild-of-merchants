extends RefCounted

const Finance = preload("res://scripts/finance_system.gd")
const MODES := ["off", "basic", "maintenance", "extended"]
const DEFAULTS := {"mode":"off", "period":7, "admin_per_rank":1.0, "road_per_neighbor":0.25,
    "port_per_level":0.5, "extra_rate":0.05, "extra_cap":20.0, "reserve_per_rank":50.0}

static func _finite_number(value: Variant) -> bool:
    return (value is int or value is float) and is_finite(float(value))

static func nonnegative(value: Variant) -> bool:
    return _finite_number(value) and value >= 0.0

static func valid_settings(settings: Variant) -> bool:
    if not settings is Dictionary or settings.get("mode") not in MODES:
        return false
    var period = settings.get("period")
    if not nonnegative(period) or period < 1 or period > 2147483647 or period != floorf(period):
        return false
    for key in ["admin_per_rank", "road_per_neighbor", "port_per_level", "extra_rate", "extra_cap", "reserve_per_rank"]:
        if not nonnegative(settings.get(key)):
            return false
    return settings.extra_rate <= 1.0

static func road_degree(w, city: String) -> int:
    var neighbors := {}
    for other in w.adj.get(city, []):
        if other != city and w.cities.has(other):
            neighbors[other] = true
    return neighbors.size()

static func run_cycle(w, settings: Dictionary, ports: Dictionary) -> void:
    var ids: Array = w.cities.keys()
    ids.sort()
    for city in ids:
        _spend(w, city, settings, ports.get(city, {}).get("port_level", 0))

static func _spend(w, city: String, settings: Dictionary, port_level: int) -> void:
    var rank := maxi(0, int(w.cities[city].rank))
    var roads := road_degree(w, city)
    var reserve: float = rank * settings.reserve_per_rank
    var funds = w.cities[city].get("funds")
    var private_before: Variant = w.city_private.get(city)
    var planned := [["public_admin", rank * settings.admin_per_rank]]
    if settings.mode in ["maintenance", "extended"]:
        planned.append(["public_maintenance", roads * settings.road_per_neighbor + port_level * settings.port_per_level])
    if not _finite_number(funds) or not is_finite(reserve) or not _finite_number(private_before):
        _reject(w, city, settings.mode, rank, roads, port_level, reserve, planned, funds, private_before)
        return
    var available := float(funds)
    var remaining := available
    var legs := []
    var entries := []
    for item in planned:
        var quote: float = item[1]
        if not nonnegative(quote):
            _reject(w, city, settings.mode, rank, roads, port_level, reserve, planned, available, private_before)
            return
        var paid := minf(quote, maxf(0.0, remaining))
        entries.append([item[0], quote, paid])
        remaining -= paid
    if settings.mode == "extended":
        var extra := minf(settings.extra_cap, maxf(0.0, remaining - reserve) * settings.extra_rate)
        entries.append(["public_discretionary", extra, extra])
    for entry in entries:
        if entry[2] > 0.0:
            legs.append(Finance.leg(Finance.public_account(city), Finance.private_account(city), entry[2], entry[0]))
    if not legs.is_empty() and not w._real_settle(legs, [city]):
        _reject(w, city, settings.mode, rank, roads, port_level, reserve, entries, available, private_before)
        return
    if w._trace.active:
        w._trace.public_spending_cycle(w.day, city, settings.mode, rank, roads, port_level, reserve,
            entries, available, private_before, true)

static func _reject(w, city: String, mode: String, rank: int, roads: int, level: int, reserve: float,
        entries: Array, funds: Variant, private_balance: Variant) -> void:
    if w._trace.active:
        w._trace.public_spending_cycle(w.day, city, mode, rank, roads, level, reserve, entries,
            funds, private_balance, false)
