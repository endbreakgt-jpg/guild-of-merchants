extends RefCounted

const MODES := ["legacy", "off", "external"]
const PROFILES := ["test_v1", "balanced_v1"]
const DEFAULT_PROFILE := "test_v1"
const DIRECTIONS := ["import", "export"]

var markets := {}
var routes := {}
var goods := {"import":[],"export":[]}
var limits := {}
var errors: Array[String] = []
var multipliers := {}
var last_trade_day := -1

var _split_capacity := false
var _day := -1
var _phase := 0
var _route_remaining := {}
var _shared_remaining := {}
var _sizes := {}
var _base_prices := {}

func configure(tables: Dictionary, cities: Dictionary, products: Dictionary, ports: Dictionary,
        profile: String = DEFAULT_PROFILE) -> void:
    _split_capacity = profile == "balanced_v1"
    markets.clear()
    routes.clear()
    goods = {"import":[],"export":[]}
    limits.clear()
    errors.clear()
    multipliers.clear()
    _sizes.clear()
    _base_prices.clear()
    restore_runtime({},-1)
    for pid in products:
        _sizes[pid] = maxi(1,int(products[pid].get("size",1)))
        _base_prices[pid] = float(products[pid].get("base",0))
    for row in tables.markets:
        var id := str(row.get("market_id","")).strip_edges()
        if id.is_empty() or markets.has(id) or str(row.get("border_kind","")) not in ["domestic","foreign","unknown"] or not _bool_field(row):
            _warn("market",id)
            continue
        markets[id] = row.duplicate()
    for row in tables.routes:
        var id := str(row.get("route_id","")).strip_edges()
        var city := str(row.get("city_id",""))
        var market := str(row.get("market_id",""))
        var transport := str(row.get("transport_mode",""))
        var period := _numeric(row.get("period_days"))
        var phase := _numeric(row.get("phase_day"))
        var capacity := _numeric(row.get("capacity"))
        var priority := _numeric(row.get("priority"))
        if id.is_empty() or routes.has(id) or not cities.has(city) or not markets.has(market) or transport not in ["sea","land"] or not _bool_field(row):
            _warn("route",id)
            continue
        if (transport == "sea" and int(ports.get(city,{}).get("port_level",0)) <= 0) or not _integer(period,1) or not _integer(phase,0) or phase >= period or not _quantity_limit(capacity) or not is_finite(priority):
            _warn("route schedule/capacity/port",id)
            continue
        routes[id] = {"id":id,"city":city,"market":market,"transport":transport,
            "enabled":bool(int(_numeric(row.enabled))),"period":int(period),"phase":int(phase),
            "capacity":capacity,"priority":priority}
        if _split_capacity:
            var imports := _numeric(row.get("import_capacity"))
            var exports := _numeric(row.get("export_capacity"))
            if not _quantity_limit(imports) or not _quantity_limit(exports) or imports + exports > capacity:
                routes.erase(id)
                _warn("direction capacity",id)
                continue
            routes[id]["direction_capacity"] = {"import":imports,"export":exports}
    var registered := {}
    for row in tables.goods:
        var route := str(row.get("route_id",""))
        var pid := str(row.get("product_id",""))
        var direction := str(row.get("direction",""))
        var maximum := _numeric(row.get("max_qty"))
        var multiplier := _numeric(row.get("price_mult"))
        var reserve := _numeric(row.get("reserve_ratio"))
        var priority := _numeric(row.get("priority"))
        var key := [route,pid,direction]
        if not routes.has(route) or not products.has(pid) or direction not in DIRECTIONS or registered.has(key) or not _bool_field(row) or not _quantity_limit(maximum) or not _nonnegative(reserve) or not is_finite(multiplier) or multiplier <= 0 or not is_finite(priority):
            _warn("good",str(key))
            continue
        if not is_finite(_base_prices[pid] * multiplier * maxf(1,maximum)):
            _warn("reference value",str(key))
            continue
        registered[key] = true
        var connection: Dictionary = routes[route]
        var market_key := [connection.market,pid,direction]
        var enabled := bool(int(_numeric(row.enabled)))
        goods[direction].append({"route":connection,"pid":pid,"maximum":maximum,"multiplier":multiplier,
            "reserve":reserve,"priority":priority,"enabled":enabled,"market_key":market_key})
        if enabled and connection.enabled:
            limits[market_key] = limits.get(market_key,0.0) + maximum
    for direction in DIRECTIONS:
        goods[direction].sort_custom(_before)
    var explicit_limits := {}
    for row in tables.limits:
        var market := str(row.get("market_id",""))
        var pid := str(row.get("product_id",""))
        var direction := str(row.get("direction",""))
        var amount := _numeric(row.get("max_per_day"))
        var key := [market,pid,direction]
        if not markets.has(market) or not products.has(pid) or direction not in DIRECTIONS or not _quantity_limit(amount) or explicit_limits.has(key):
            _warn("shared market limit",str(key))
            continue
        explicit_limits[key] = true
        limits[key] = amount
    if _split_capacity:
        for direction in DIRECTIONS:
            goods[direction] = goods[direction].filter(func(item):
                if not item.enabled or not item.route.enabled or _numeric(markets[item.route.market].enabled) == 0:
                    return true
                if explicit_limits.has(item.market_key):
                    return true
                _warn("missing explicit market limit", str([item.route.id,item.pid,direction]))
                return false)

func _before(a: Dictionary, b: Dictionary) -> bool:
    if a.route.priority != b.route.priority:
        return a.route.priority < b.route.priority
    if a.priority != b.priority:
        return a.priority < b.priority
    if a.route.id != b.route.id:
        return a.route.id < b.route.id
    return a.pid < b.pid

func _warn(section: String, id: String) -> void:
    var message := "MAP外交易設定を除外しました (%s): %s" % [section,id]
    errors.append(message)
    push_warning(message)

func _numeric(value: Variant) -> float:
    if value is int or value is float:
        return float(value)
    if value is String and value.is_valid_float():
        return value.to_float()
    return NAN

func _nonnegative(value: float) -> bool:
    return is_finite(value) and value >= 0.0

func _quantity_limit(value: float) -> bool:
    return _nonnegative(value) and value <= 2147483647.0

func _integer(value: float, minimum: int) -> bool:
    return _nonnegative(value) and value >= minimum and value <= 2147483647.0 and floor(value) == value

func _bool_field(row: Dictionary) -> bool:
    return _numeric(row.get("enabled")) in [0.0,1.0]

func set_multiplier(route_id: String, multiplier: float) -> bool:
    if not routes.has(route_id) or not _nonnegative(multiplier) or multiplier > 1.0:
        return false
    if multiplier == 1.0:
        multipliers.erase(route_id)
    else:
        multipliers[route_id] = multiplier
    return true

func restore_runtime(saved_multipliers: Dictionary, saved_day: int) -> void:
    multipliers = saved_multipliers.duplicate()
    last_trade_day = saved_day
    _day = -1
    _phase = 0
    _route_remaining.clear()
    _shared_remaining.clear()

func _scheduled(route: Dictionary, day: int) -> bool:
    return day % int(route.period) == int(route.phase)

func _capacity(route: Dictionary) -> float:
    return route.capacity * multipliers.get(route.id,1.0)

var _settlement_failed := false

func start_day(day: int) -> bool:
    if day <= last_trade_day or day == _day:
        return false
    _day = day
    _phase = 1
    _settlement_failed = false
    _shared_remaining = limits.duplicate()
    _route_remaining.clear()
    for route in routes.values():
        if _split_capacity:
            for direction in DIRECTIONS:
                _route_remaining[[route.id,direction]] = _direction_capacity(route,direction)
        else:
            _route_remaining[route.id] = _capacity(route)
    return true

func _direction_capacity(route: Dictionary, direction: String) -> float:
    return route.direction_capacity[direction] * multipliers.get(route.id,1.0)

# The World callback commits goods and money together and acknowledges success.
func run_phase(day: int, direction: String, stock: Dictionary, transfer: Callable, observe: Callable = Callable(),
        import_limit: Callable = Callable()) -> void:
    if day != _day or (direction == "import" and _phase != 1) or (direction == "export" and _phase != 2):
        return
    if direction not in DIRECTIONS:
        return
    _phase += 1
    for item in goods[direction]:
        var route: Dictionary = item.route
        var pid: String = item.pid
        var size: int = _sizes[pid]
        var scheduled := _scheduled(route,day)
        var shared: float = _shared_remaining.get(item.market_key,0.0)
        var capacity_key = [route.id,direction] if _split_capacity else route.id
        var remaining: float = _route_remaining[capacity_key]
        var exportable = null
        var requested: float = item.maximum
        var status := "executed"
        var quantity := 0
        if not item.enabled or not route.enabled or int(_numeric(markets[route.market].enabled)) == 0:
            status = "disabled"
        elif not scheduled:
            status = "not_scheduled"
        elif multipliers.get(route.id,1.0) == 0.0:
            status = "stopped"
        elif requested < 1:
            status = "goods_limit"
        elif shared < 1:
            status = "market_limit"
        elif remaining < size:
            status = "route_capacity"
        else:
            var ceiling := minf(requested,minf(shared,remaining/size))
            if direction == "export":
                var record: Dictionary = stock.get(route.city,{}).get(pid,{})
                if record.is_empty():
                    status = "unregistered"
                else:
                    exportable = maxf(0.0,float(record.qty)-maxf(1.0,float(record.target))*item.reserve)
                    ceiling = minf(ceiling,exportable)
                    if ceiling < 1:
                        status = "protected_stock"
            quantity = floori(ceiling) if status == "executed" else 0
        var unit_price: float = _base_prices[pid] * item.multiplier
        var finance_requested := quantity
        var affordable := quantity
        if quantity > 0 and direction == "import" and import_limit.is_valid():
            affordable = clampi(import_limit.call(route.city, quantity, unit_price),0,quantity)
            quantity = affordable
            if quantity == 0:
                status = "insufficient_funds"
        if quantity > 0:
            if transfer.call(route.city, pid, direction, quantity, unit_price, route.market, route.id):
                _route_remaining[capacity_key] = remaining - quantity * size
                _shared_remaining[item.market_key] = shared - quantity
            else:
                quantity = 0
                status = "settlement_failed"
                _settlement_failed = true
        if observe.is_valid():
            var constraints := PackedStringArray()
            if status == "executed" and quantity < floori(requested):
                if floori(shared) == quantity:
                    constraints.append("market_limit")
                if floori(remaining / size) == quantity:
                    constraints.append("route_capacity")
                if exportable != null and floori(exportable) == quantity:
                    constraints.append("protected_stock")
            elif status not in ["executed","not_scheduled","disabled"]:
                constraints.append(status)
            if affordable > 0 and affordable < finance_requested:
                constraints.append("insufficient_funds")
            var event := {"day":day,"route_id":route.id,"market_id":route.market,"city_id":route.city,
                "mode":route.transport,"direction":direction,"pid":pid,"scheduled":scheduled,
                "requested":requested if scheduled else 0,"executed":quantity,"unit_size":size,
                "capacity_used":quantity * size,"capacity_left":_route_remaining[capacity_key],
                "shared_limit_left":_shared_remaining.get(item.market_key,0.0),"unit_price_ref":unit_price,
                "value_ref":unit_price * quantity,"status":status,"limit_reasons":"|".join(constraints),
                "capacity_before":remaining,"market_limit":limits.get(item.market_key,0.0),
                "market_before":shared,"reserve_ratio":item.reserve,"exportable_before":exportable}
            if direction == "import" and import_limit.is_valid() and finance_requested > 0:
                event.merge({"finance_requested":finance_requested,"affordable":affordable})
            observe.call(event)
    if direction == "export" and not _settlement_failed:
        last_trade_day = day

func route_daily(day: int) -> Array[Dictionary]:
    var rows: Array[Dictionary] = []
    var ids := routes.keys()
    ids.sort()
    for id in ids:
        var route: Dictionary = routes[id]
        var scheduled := _scheduled(route,day)
        var capacity := _capacity(route)
        var enabled: bool = route.enabled and int(_numeric(markets[route.market].enabled)) == 1
        var left: float = _route_remaining.get(id,capacity)
        var directional := {}
        if _split_capacity:
            left = capacity
            for direction in DIRECTIONS:
                var own := _direction_capacity(route,direction)
                var rest: float = _route_remaining.get([id,direction],own)
                directional[direction+"_effective_capacity"] = own
                directional[direction+"_used"] = own - rest
                directional[direction+"_left"] = rest
                left -= own - rest
        var row := {"day":day,"route_id":id,"city_id":route.city,"market_id":route.market,"mode":route.transport,
            "scheduled":scheduled,"enabled":enabled,"multiplier":multipliers.get(id,1.0),"capacity":route.capacity,
            "effective_capacity":capacity,"capacity_used":capacity-left,"capacity_left":left}
        row.merge(directional)
        rows.append(row)
    return rows
