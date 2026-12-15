extends RefCounted

const PurposeOrders = preload("res://scripts/purpose_orders.gd")
const OrderDemand = preload("res://scripts/purpose_order_demand.gd")
const PurposeStock = preload("res://scripts/purpose_stock.gd")
const Master = preload("res://scripts/economy_master.gd")
const Production = preload("res://scripts/production_system.gd")
const Household = preload("res://scripts/household_demand_system.gd")
const MarketPrice = preload("res://scripts/market_price_system.gd")
const Local = preload("res://scripts/local_supply.gd")
var _external := {}
const Regional = preload("res://scripts/regional_price.gd")
const LOCAL_SCHEMA := 2
const PURPOSE_SCHEMA := 3
const PROFILE := "economy_v1"
const SCHEMA := 1
const EPSILON := 0.000001
const ROUNDING_EPSILON := 0.000000001
const THRESHOLD := 0.000000001
const REGIONAL_HISTORY_DAYS := 60
const DAYS_BY_STOCK := {"low": [2.0, 3.0], "standard": [3.0, 5.0], "high": [5.0, 10.0]}
const C_PHASES := ["current_normal_used", "current_substitute_used", "deferred_normal_used", "deferred_substitute_used"]
const QUANTITIES := ["incoming", "base_output", "processing_output", "processing_input", "maintenance_used",
    "supplement_used", "current_normal_used", "current_substitute_used", "deferred_normal_used",
    "deferred_substitute_used", "business_used", "public_used"]

var _purpose: PurposeStock
var _purpose_orders: PurposeOrders
var _purpose_book := {}
var _regional: Regional
var _regional_reference := {}
var _regional_offers := {}
var _regional_settings := {}
var _regional_history := {}
var _regional_models := {}
var _master: Master
var _production: Production
const ALE = {"mode":"ale_v1","city":"RE0003","group":"DG10","pid":"PR007","factor":3,"start":134,"end":144}
var _ale_trial := false
var _household: Household
var _household_dir: String
var _metadata: Dictionary = {}
var _services: Dictionary = {}
var _nominal: Dictionary = {}
var _registered_since := {}
var _markets: Dictionary = {}
var _fixed_price: Dictionary = {}
var _price_system: MarketPrice
var _land_transport := false
var _normal: Dictionary = {}
var _fixed_funds: Dictionary = {}


func initialize(opts: Dictionary, map: Dictionary, fixed_funds: Dictionary, regional_costs: Dictionary = {}) -> Dictionary:
    var master := Master.new()
    var loaded := master.load_profile(opts.master_dir)
    if not loaded.ok:
        return failure("invalid economy master", loaded.errors)
    var canonical := master.snapshot()
    var first: int = opts.start_day + 1
    var production := Production.new()
    var built := production.configure_market(master, first, opts.schedule)
    if not built.ok:
        return built
    var household := Household.new()
    built = household.configure(master, opts.household_dir, first)
    if not built.ok:
        return built
    var reader := ServiceReader.new()
    var requirements := reader.load_rules(opts.service_dir)
    if not reader.errors.is_empty():
        return failure("invalid service requirements", reader.errors)
    var products := {}
    for pid in sorted_keys(canonical.products):
        var p: Dictionary = canonical.products[pid]
        if p.initial_flow == "A" and pid != Master.HORSE:
            products[pid] = {"name": p.name, "base": p.base_price, "size": p.carry_size,
                "logistics_class": p.logistics_class, "trade_channel": p.trade_channel,
                "initial_flow": p.initial_flow, "decay_review": p.decay_review, "origin": p.origin}
    var scales := {}
    for cid in sorted_keys(canonical.cities):
        if not map.cities.has(cid):
            return failure("city missing from World geography: " + cid)
        scales[cid] = {"warehouse_cap_300": float(map.warehouses.get(cid, {}).get("capacity", 0)) / 300.0,
            "admin": canonical.cities[cid].admin_scale, "road_degree": map.adj[cid].size(),
            "port_level": map.ports.get(cid, {}).get("port_level", 0)}
    var services := {}
    for cid in scales:
        services[cid] = {}
        for key in sorted_keys(requirements):
            var rule: Dictionary = requirements[key]
            if not products.has(rule.product_id):
                var error: Dictionary = reader.bad_reference(key)
                return failure("invalid service product", [error])
            var quantity: float = rule.qty_per_scale * scales[cid][rule.scale_basis] / rule.period_days
            if not quantity_valid(quantity):
                return failure("invalid scaled service: " + cid + ":" + key)
            if quantity > 0.0:
                if not services[cid].has(rule.product_id):
                    services[cid][rule.product_id] = []
                services[cid][rule.product_id].append({"id": key, "kind": rule.kind, "desired": quantity})

    var supply := production.get_nominal_projection()
    var demand := household.get_nominal_projection()
    var markets := {}
    var initial := {}
    var prices := {}
    var nominal := {}
    var reserve_days: Array = DAYS_BY_STOCK[opts.reserve]
    for cid in scales:
        markets[cid] = {}
        initial[cid] = {}
        prices[cid] = {}
        nominal[cid] = {}
        for pid in sorted_keys(canonical.products):
            var industrial: Dictionary = supply.get(cid, {}).get(pid, {})
            var h: float = demand.get(cid, {}).get(pid, 0.0)
            var base: float = industrial.get("base_output", 0.0)
            var output: float = base + industrial.get("processing_output", 0.0)
            var inputs: float = industrial.get("processing_input", 0.0)
            var business: float = industrial.get("maintenance_daily", 0.0) + industrial.get("supplement_daily", 0.0)
            var public := 0.0
            for claim in services[cid].get(pid, []):
                if claim.kind == "business":
                    business += claim.desired
                else:
                    public += claim.desired
            var need: float = inputs + h + business + public
            var perishable: bool = canonical.products[pid].decay_review == "H"
            var target := maxf(output * (2.0 if perishable else 3.0), need * (2.0 if perishable else 10.0))
            if not quantity_valid(target):
                return failure("nonfinite nominal target: " + cid + ":" + pid)
            nominal[cid][pid] = {"s": output, "i": inputs, "h": h, "b": business, "p": public,
                "target": target, "base": base}
            if not products.has(pid):
                if output > 0.0 or need > 0.0:
                    return failure("non-traded product has active nominal flow: " + cid + ":" + pid)
                continue
            if output <= THRESHOLD and inputs + business + public <= THRESHOLD and h < 0.02:
                continue
            var supply_days: float = reserve_days[0]
            var demand_days: float = reserve_days[1]
            if perishable:
                supply_days = minf(2.0, supply_days)
                demand_days = minf(2.0, demand_days)
            var qty := maxf(output * supply_days, need * demand_days)
            if products[pid].origin == "I":
                qty = 0.0
            if not quantity_valid(qty):
                return failure("nonfinite opening stock: " + cid + ":" + pid)
            markets[cid][pid] = {"target": target, "prod": base, "cons": h}
            initial[cid][pid] = {"qty": qty, "target": target, "prod": base, "cons": h}
            prices[cid][pid] = products[pid].base

    var mode: String = opts.get("market_reconstruction_mode", "")
    if mode in [Regional.MODE, Local.MODE]:
        var regional := Regional.new()
        if not regional.configure(map.cities, map.routes, regional_costs, products, nominal):
            return failure("invalid regional price structure")
        _regional = regional
        _regional_settings = {"cities": map.cities.duplicate(true), "roads": map.routes.duplicate(true),
            "costs": regional_costs.duplicate(true), "products": products.duplicate(true)}
        _regional_history = {"day": opts.start_day, "segments": [
            {"day": opts.start_day, "closed": [], "structure": regional.fingerprint()}]}
        _regional_models[regional.fingerprint()] = regional
        _regional_reference = regional.reference_map()
        prices = regional.market_references(initial)
    elif opts.get("price_policy", MarketPrice.FIXED) != MarketPrice.FIXED:
        var policy := MarketPrice.new()
        if not policy.initialize(opts.price_policy, products, initial, opts.start_day):
            return failure("invalid or incomplete market price classification")
        _price_system = policy
    if opts.has("market_reconstruction_mode"):
        var quantities := {}
        for cid in initial:
            quantities[cid] = {}
            for pid in initial[cid]:
                quantities[cid][pid] = initial[cid][pid].qty
        var source := FileAccess.get_file_as_string(PurposeStock.PRIORITY_PATH)
        var purpose := PurposeStock.new()
        if not purpose.initialize(canonical, quantities, source, production.purpose_inputs()):
            return failure("invalid purpose priority or opening allocation")
        _purpose = purpose
    _meta_init(opts, canonical, requirements, map, fixed_funds)
    if _price_system != null:
        _metadata.merge({"schema": LOCAL_SCHEMA, "price_policy": opts.price_policy,
            "price_fingerprint": _price_system.fingerprint()}, true)
    if _purpose != null:
        var csv_hash := FileAccess.get_sha256(PurposeStock.PRIORITY_PATH)
        _metadata.merge({"schema": PURPOSE_SCHEMA, "market_reconstruction_mode": PurposeStock.MODE,
            "purpose_fingerprint": (PurposeStock.POLICY + ":" + csv_hash).sha256_text()}, true)
    _master = master
    _production = production
    _household = household
    _household_dir = opts.household_dir
    _services = services
    _land_transport = opts.get("land_policy", "off") in ["direct_v1", "mixed_relay_v1"]
    for pid in products:
        _normal[pid] = true
    _nominal = nominal
    _markets = markets
    _fixed_price = prices.duplicate(true)
    _fixed_funds = fixed_funds.duplicate(true)
    var references := _regional_reference if _regional != null else prices
    if _purpose != null:
        var opening := _purpose_later_claims(_household, references)
        if not opening.ok:
            return opening
        _purpose.protect(_production.purpose_claims(first) + opening.claims, _production.purpose_base_floor(first))
        if not _purpose.error.is_empty():
            return failure(_purpose.error)
    if mode in [OrderDemand.MODE, Regional.MODE, Local.MODE]:
        var orders := PurposeOrders.new()
        if not orders.configure(canonical, products, nominal, map):
            return failure("invalid purpose order geography")
        var starting: int = opts.start_day
        var prepared := orders.prepare(starting, PurposeOrders.Book.empty(starting - 1), _purpose,
            _production, _household, _services, references, fixed_funds, false, _regional, mode == Local.MODE)
        if not prepared.ok:
            return prepared
        _purpose_orders = orders
        _purpose_book = prepared.book
        _metadata.merge({"schema": PurposeOrders.SCHEMA, "market_reconstruction_mode": OrderDemand.MODE,
            "order_fingerprint": orders.fingerprint(_metadata.purpose_fingerprint)}, true)
        if _regional != null:
            _regional_offers = prepared.offers
            _metadata.merge({"schema": Regional.SCHEMA, "market_reconstruction_mode": Regional.MODE,
                "price_policy": Regional.MODE, "price_fingerprint": _regional.fingerprint(),
                "offer_fingerprint": JSON.stringify(PurposeOrders.Offers.POLICY, "", true, true).sha256_text()}, true)
        if mode == Local.MODE:
            _external = prepared.external
            _metadata.merge({"schema": 6, "market_reconstruction_mode": mode,
                "local_fingerprint": (Local.POLICY + _metadata.order_fingerprint).sha256_text()}, true)
    return {"ok": true, "products": products, "stock": initial, "price": prices}


func _meta_init(opts: Dictionary, canonical: Dictionary, rules: Dictionary, map: Dictionary, funds: Dictionary) -> void:
    _metadata = {"profile": PROFILE, "schema": SCHEMA, "reserve": opts.reserve, "schedule": opts.schedule,
        "start_day": opts.start_day, "fingerprint": JSON.stringify([canonical, rules, map, funds], "", true, true).sha256_text()}


func get_nominal() -> Dictionary:
    return _nominal.duplicate(true)


func get_catalog() -> Dictionary:
    return _master.snapshot()


func enable_ale_trial(day: int) -> bool:
    if _ale_trial or day != 119 or _household._state.last_day != day or _regional == null or _external.is_empty():
        return false
    var plan: Dictionary = _household._catalog.plans.get(ALE.city + ":" + ALE.group, {})
    if plan.get("city_id") != ALE.city or plan.get("group_id") != ALE.group or ALE.factor != 3 or ALE.end - ALE.start != 10:
        return false
    if not _household._catalog.groups[ALE.group].products.has(ALE.pid):
        return false
    _ale_trial = true
    return true


func prepare(day: int, markets: Dictionary, prices: Dictionary, funds: Dictionary, incoming: Dictionary,
    detail: bool, fail_at: String, revised_roads: Variant = null, audit := false, merchant_inputs = null, sync_forecast := false) -> Dictionary:
    if not (fail_at in ["", "production", "household", "service", "commit"]
            or ((_price_system != null or _regional != null) and fail_at == "price") or (_purpose != null and fail_at == "purpose")
            or (not _external.is_empty() and fail_at in ["forecast", "external"])
            or (_purpose_orders != null and fail_at == "orders") or (_regional != null and fail_at == "offer")):
        return failure("unknown trial failure injection point")
    if revised_roads != null and (_regional == null or not revised_roads is Array):
        return failure("invalid regional road revision")
    var validated := _validate_market(markets, prices, funds)
    if not validated.ok:
        return validated
    if _regional != null and (_regional_history.day != day - 1 or prices != _regional.market_references(markets)):
        return failure("invalid opening regional price or day")
    if _price_system != null and not _price_system.accepts_opening(day - 1, prices):
        return failure("invalid opening price or price day")
    for cid in incoming:
        if not cid is String or not _markets.has(cid) or not incoming[cid] is Dictionary:
            return failure("invalid incoming city")
        for pid in incoming[cid]:
            if not pid is String or not markets[cid].has(pid) or not quantity_valid(incoming[cid][pid]):
                return failure("invalid incoming product or quantity: %s:%s" % [cid, pid])
            if _purpose != null and incoming[cid][pid] != 0.0:
                return failure("purpose_stock_v1 rejects unattributed incoming stock")
    var purpose: PurposeStock
    var today := _household
    if _ale_trial:
        if revised_roads != null:
            return failure("incompatible road revision")
        var factor: int = ALE.factor if day >= ALE.start and day < ALE.end else 1
        today = _household.with_ale_factor(factor)
    var later := []
    var references := _regional_reference if _regional != null else prices
    if _purpose != null:
        if not _purpose.valid(validated.quantities):
            return failure("opening purpose stock does not match physical markets")
        purpose = _purpose.fork()
        purpose.observe = detail
        var planned := _purpose_later_claims(today, references)
        if not planned.ok:
            return planned
        later = planned.claims
    var b := _production.prepare_market_day(day, validated.quantities, incoming, purpose, later)
    if not b.ok:
        return b
    if fail_at == "production":
        return failure("injected failure after production")
    var household_stock: Dictionary = b.report.closing_stock
    if purpose != null:
        if not purpose.allocate(later, 3):
            return failure(purpose.error)
        household_stock = {}
        for cid in purpose.rows:
            household_stock[cid] = {}
            for pid in purpose.rows[cid]:
                household_stock[cid][pid] = purpose.available(cid, pid, "household", true)
    var c: Dictionary
    if _price_system == null and _regional == null:
        c = today.prepare_market_day(day, household_stock)
    else:
        c = today.prepare_market_day(day, household_stock, references)
    if not c.ok:
        return c
    if fail_at == "household":
        return failure("injected failure after household")
    var quantities: Dictionary = c.report.closing_stock
    if purpose != null:
        for cid in c.report.flows:
            for pid in c.report.flows[cid]:
                var used := 0.0
                for key in C_PHASES:
                    used += c.report.flows[cid][pid].get(key, 0.0)
                if not purpose.use(cid, pid, "household", used, day, true):
                    return failure(purpose.error)
        if not purpose.allocate(later, 4):
            return failure(purpose.error)
    var service_rows := {}
    var flows := {}
    var world := {}
    var closing := {}
    var max_residual := 0.0
    var closing_quantities := {}
    for cid in markets:
        closing[cid] = {}
        closing_quantities[cid] = {}
        flows[cid] = {}
        for pid in sorted_keys(markets[cid]):
            var opening: float = markets[cid][pid].qty
            var in_b: Dictionary = b.report.flows.get(cid, {}).get(pid, {})
            var in_c: Dictionary = c.report.flows.get(cid, {}).get(pid, {})
            var available: float = quantities.get(cid, {}).get(pid, 0.0)
            if purpose != null:
                available = PurposeStock.total(purpose.rows[cid][pid])
            var row := {"opening": opening, "closing": available, "correction": in_b.get("correction", 0.0) + in_c.get("correction", 0.0)}
            for field in QUANTITIES:
                row[field] = in_c.get(field, 0.0) if field in C_PHASES else in_b.get(field, 0.0)
            var claims: Array = _services[cid].get(pid, [])
            var total := 0.0
            for claim in claims:
                total += claim.desired
            if not quantity_valid(total):
                return failure("nonfinite service total: " + cid + ":" + pid)
            var ratio := available / total if available < total else 1.0
            var purpose_ratios := {}
            if purpose != null:
                for claim in claims:
                    purpose_ratios[claim.kind] = purpose_ratios.get(claim.kind, 0.0) + claim.desired
                for kind in purpose_ratios:
                    var need: float = purpose_ratios[kind]
                    purpose_ratios[kind] = minf(1.0, purpose.available(cid, pid, kind) / need)
            for claim in claims:
                var used: float = claim.desired * (ratio if purpose == null else purpose_ratios[claim.kind])
                if purpose != null and not purpose.use(cid, pid, claim.kind, used, day):
                    return failure(purpose.error)
                row[claim.kind + "_used"] += used
                if detail:
                    service_rows[cid + ":" + claim.id] = {"city": cid, "product": pid, "kind": claim.kind,
                        "desired": claim.desired, "used": used, "unmet": maxf(0.0, claim.desired - used)}
            var remaining: float = available - row.business_used - row.public_used
            if remaining < 0.0:
                row.correction -= remaining
            row.closing = maxf(0.0, remaining)
            var residual := _residual(row)
            if residual > EPSILON or not quantity_valid(row.correction) or row.correction > ROUNDING_EPSILON:
                return failure("invalid city balance: " + cid + ":" + pid)
            max_residual = maxf(max_residual, residual)
            closing[cid][pid] = _market_fields(cid, pid)
            closing[cid][pid]["qty"] = row.closing
            if purpose != null:
                closing_quantities[cid][pid] = row.closing
            flows[cid][pid] = row
            if not world.has(pid):
                world[pid] = row.duplicate()
            else:
                for field in row:
                    world[pid][field] += row[field]
    for by_city in [b.report.flows, c.report.flows, quantities]:
        for cid in by_city:
            for pid in by_city[cid]:
                if not markets.get(cid, {}).has(pid):
                    return failure("unregistered output or consumption: " + cid + ":" + pid)
    for pid in world:
        var residual := _residual(world[pid])
        if residual > EPSILON:
            return failure("invalid world balance: " + pid)
        max_residual = maxf(max_residual, residual)
    if fail_at == "service":
        return failure("injected failure after service")
    var report := {"ok": true, "day": day, "schema": _metadata.schema, "max_residual": max_residual}
    var candidate := {"ok": true, "stock": closing, "production": b.candidate, "household": c.candidate, "report": report}
    var closing_regional := _regional
    var closing_reference := references
    if _regional != null:
        var state := _prepare_regional_revision(day, revised_roads)
        if state.is_empty():
            return failure("invalid regional road revision")
        if fail_at == "price":
            return failure("injected failure after regional price")
        closing_regional = state.model
        closing_reference = _regional_reference if closing_regional == _regional else closing_regional.reference_map()
        candidate["price"] = closing_regional.market_references(closing)
        candidate["regional_model"] = closing_regional
        candidate["regional_reference"] = closing_reference
        candidate["regional_history"] = state.history
        candidate["regional_models"] = state.models
        if detail:
            report["regional_structure"] = closing_regional.fingerprint()
    elif _price_system != null:
        var priced := _price_system.prepare(day, prices, closing, detail)
        if priced.is_empty() or fail_at == "price":
            return failure("injected failure after price" if fail_at == "price" else "invalid closing price")
        candidate.merge({"price": priced.price, "price_state": priced.state})
        if detail:
            report["prices"] = priced.observation
    if purpose != null:
        var planned := _purpose_later_claims(c.candidate, closing_reference if _regional != null else candidate.price)
        if not planned.ok:
            return planned
        var next_day := day + 1
        var claims: Array = b.candidate.purpose_claims(next_day) + planned.claims
        var floor_supply: Dictionary = b.candidate.purpose_base_floor(next_day)
        var protected := purpose.protect(claims, floor_supply, detail)
        if merchant_inputs != null:
            merchant_inputs.merge({"claims": claims, "floor": floor_supply})
        if not purpose.error.is_empty() or not purpose.valid(closing_quantities):
            return failure("invalid closing purpose stock: " + purpose.error)
        if fail_at == "purpose":
            return failure("injected failure after purpose validation")
        candidate["purpose"] = purpose
        if detail:
            report["purpose"] = {"balances": purpose.observed_balances(),
                "protection": protected, "activity": purpose.observed_activity(),
                "substitution_limits": _purpose_substitution_limits(c.report, b.report.flows, household_stock)}
    if _purpose_orders != null:
        var planner := _purpose_orders
        if sync_forecast and revised_roads != null:
            # The live planner remains usable until this entire day is adopted.
            planner = PurposeOrders.new()
            planner._products = _purpose_orders._products
            planner._nominal = _purpose_orders._nominal
            planner._demand = _purpose_orders._demand
            var active: Array = _regional_settings.roads.filter(func(r): return not r.route_id in revised_roads)
            if not planner._roads.configure({"cities":_regional_settings.cities, "routes":active}):
                return failure("invalid forecast graph")
            candidate["revised_planner"] = planner
        var orders := planner.prepare(day, _purpose_book, purpose, b.candidate, c.candidate,
            _services, closing_reference if _regional != null else candidate.price, funds, detail, closing_regional, not _external.is_empty(), fail_at, merchant_inputs)
        if not orders.ok:
            return orders
        if fail_at == "orders":
            return failure("injected failure after purpose order validation")
        if orders.has("external"):
            candidate["external"] = orders.external
            if audit:
                report["flows"] = flows
                report["projection_days"] = orders.projection_days
                if _ale_trial:
                    report["ale"] = {"classes":c.report.classes["RE0003:DG10"],
                        "available":household_stock.RE0003, "prices":references.RE0003,
                        "substitutions":c.report.substitutions.filter(func(x): return x.city_id == ALE.city and x.group_id == ALE.group)}
                    if merchant_inputs != null:
                        report.ale["forecast"] = merchant_inputs.demand.demand.RE0003.PR007.household
            if detail:
                report["external"] = orders.external.duplicate(true)
        candidate["purpose_book"] = orders.book
        if _regional != null:
            if fail_at == "offer":
                return failure("injected failure after regional offer validation")
            candidate["regional_offers"] = orders.offers
            if detail:
                report["regional_offers"] = orders.offers.duplicate(true)
        if detail:
            report["purpose_orders"] = orders.observation
    if detail:
        var industry: Dictionary = b.report
        var household: Dictionary = c.report
        industry.erase("closing_stock")
        industry.erase("flows")
        industry.erase("world")
        household.erase("closing_stock")
        household.erase("flows")
        household.erase("world")
        report.merge({"flows": flows, "world": world, "industry": industry, "household": household, "service": service_rows})
    return candidate


func adopt(candidate: Dictionary) -> void:
    if candidate.has("revised_planner"):
        _purpose_orders = candidate.revised_planner
    if candidate.has("regional_model"):
        if candidate.has("external"):
            _external = candidate.external
        _regional = candidate.regional_model
        _regional_reference = candidate.regional_reference
        _regional_history = candidate.regional_history
        _regional_models = candidate.regional_models
        _regional_offers = candidate.regional_offers
    if candidate.has("purpose_book"):
        _purpose_book = candidate.purpose_book
    if candidate.has("purpose"):
        _purpose = candidate.purpose
    _production = candidate.production
    _household = candidate.household
    if _price_system != null:
        _price_system.adopt(candidate.price_state)


func _purpose_later_claims(household: Household, prices: Dictionary) -> Dictionary:
    var projection := household.get_price_projection(prices)
    if not projection.ok:
        return projection
    var repayment := household.land_dated_repayment(projection, 1)
    var claims := []
    for cid in projection.quantities:
        for pid in projection.quantities[cid]:
            var amount: float = projection.quantities[cid][pid] + repayment.get(cid, {}).get(pid, {}).get("1", 0.0)
            if amount > 0.0:
                claims.append(PurposeStock.claim(3, cid, pid, "household", amount))
    for cid in _services:
        for pid in _services[cid]:
            for service in _services[cid][pid]:
                claims.append(PurposeStock.claim(4, cid, pid, service.kind, service.desired))
    return {"ok": true, "claims": claims}


# A zero household allocation after earlier production is a diagnostic, not a
# claim that the blocked candidate would satisfy the lot if production were rerun.
func _purpose_substitution_limits(report: Dictionary, industry: Dictionary, permitted: Dictionary) -> Array:
    var result := []
    for address in report.classes:
        var city: String = address.get_slice(":", 0)
        var group: String = address.get_slice(":", 1)
        for tier in report.classes[address]:
            var row: Dictionary = report.classes[address][tier]
            if row.current.unmet <= EPSILON and row.deferred.consumption.unmet <= EPSILON:
                continue
            var info := _household.get_substitution_info(group, city, tier)
            for source in info.get("eligible_targets", {}):
                var current: Dictionary = row.current.products.get(source, {})
                var overdue: Dictionary = row.deferred.consumption.products.get(source, {})
                if maxf(current.get("unmet_before_substitution", 0.0), overdue.get("unmet_before_substitution", 0.0)) <= EPSILON:
                    continue
                for target in info.eligible_targets[source]:
                    if permitted.get(city, {}).get(target, 0.0) > EPSILON:
                        continue
                    var used: Dictionary = industry.get(city, {}).get(target, {})
                    var earlier: float = used.get("maintenance_used", 0.0) + used.get("supplement_used", 0.0) + used.get("processing_input", 0.0)
                    if earlier > EPSILON:
                        result.append({"city": city, "group": group, "tier": tier, "source": source,
                            "target": target, "earlier_industry_use": earlier,
                            "household_precedes_industry": _purpose.priority[target].begins_with("H")})
    return result


func purpose_order_snapshot() -> Dictionary:
    return _purpose_book.duplicate(true)


func purpose_orders_unchanged(before: Dictionary) -> bool:
    return _purpose_book == before


func purpose_view(city: String, pid: String) -> Dictionary:
    return {} if _purpose == null else _purpose.view(city, pid)


func purpose_snapshot() -> Dictionary:
    return {} if _purpose == null else _purpose.rows.duplicate(true)


func purpose_unchanged(before: Dictionary) -> bool:
    return _purpose != null and _purpose.rows == before


func _regional_for_roads(closed: Array) -> Regional:
    var model := Regional.new()
    if not model.configure(_regional_settings.cities, _regional_settings.roads, _regional_settings.costs,
            _regional_settings.products, _nominal, closed):
        return null
    return model


func _prepare_regional_revision(day: int, closed: Variant) -> Dictionary:
    var segments: Array = _regional_history.segments.duplicate()
    var models := _regional_models.duplicate()
    var model := _regional
    if closed != null:
        var ordered: Array = closed.duplicate()
        if not ordered.all(func(id): return id is String):
            return {}
        ordered.sort()
        if ordered != segments.back().closed:
            model = _regional_for_roads(ordered)
            if model == null:
                return {}
            segments.append({"day": day, "closed": ordered, "structure": model.fingerprint()})
            models[model.fingerprint()] = model
    var first := maxi(_metadata.start_day, day - REGIONAL_HISTORY_DAYS + 1)
    while segments.size() > 1 and segments[1].day <= first:
        segments.pop_front()
    if segments[0].day != first:
        segments[0] = segments[0].merged({"day": first}, true)
    for key in models.keys():
        if not segments.any(func(segment): return segment.structure == key):
            models.erase(key)
    return {"model": model, "models": models, "history": {"day": day, "segments": segments}}


func _restore_regional(value: Variant, day: int, prices: Dictionary, stock: Dictionary) -> Dictionary:
    if not value is Dictionary or value.size() != 2 or not integer_valid(value.get("day"), day, day) or not value.get("segments") is Array:
        return {}
    var segments: Array = value.segments.duplicate(true)
    if segments.is_empty() or segments.size() > REGIONAL_HISTORY_DAYS:
        return {}
    var first := maxi(_metadata.start_day, day - REGIONAL_HISTORY_DAYS + 1)
    var previous := first - 1
    var previous_key := ""
    var models := {}
    var model: Regional
    for segment in segments:
        if not segment is Dictionary or segment.size() != 3 or not integer_valid(segment.get("day"), previous + 1, day)                 or not segment.get("structure") is String or not segment.get("closed") is Array:
            return {}
        if previous == first - 1 and int(segment.day) != first:
            return {}
        var ordered: Array = segment.closed.duplicate()
        if not ordered.all(func(id): return id is String):
            return {}
        ordered.sort()
        if ordered != segment.closed or segment.structure == previous_key:
            return {}
        model = _regional_for_roads(ordered)
        if model == null or model.fingerprint() != segment.structure:
            return {}
        models[segment.structure] = model
        previous = int(segment.day)
        segment.day = previous
        previous_key = segment.structure
    if model.market_references(stock) != prices:
        return {}
    return {"model": model, "models": models, "history": {"day": day, "segments": segments}}


func regional_signature() -> Dictionary:
    var state := {"history": _regional_history.duplicate(true), "offers": regional_offers()}
    if not _external.is_empty():
        state["external"] = _external.duplicate(true)
    return state


func external_view(city: String, pid: String) -> Dictionary:
    if _external.is_empty():
        return {}
    var view := purpose_view(city, pid)
    if view.get("registered", false):
        var total: float = _external.protection.get(city, {}).get(pid, view.protected)
        view["extra_protection"] = total - view.protected
        view["sale_quantity"] = maxf(0, view.free - total - view.handoff)
        view["purchase_limit"] = floori(view.sale_quantity)
    return view



func regional_structure() -> Dictionary:
    return {} if _regional == null else _regional.structure()


func regional_margins() -> Dictionary:
    if _regional == null:
        return {}
    return PurposeOrders.Offers.material_margins(_regional, _production.nominal_recipe_rows(), _regional_offers)


func regional_offers() -> Dictionary:
    return _regional_offers.duplicate(true)


func price_parameters() -> Dictionary:
    if _regional != null:
        return {"policy": Regional.MODE, "structure": _regional.fingerprint(), "standard_capacity": Regional.Routes.CAPACITY,
            "load_factor": Regional.Routes.LOAD_FACTOR, "service_per_day": Regional.Routes.SERVICE_PER_DAY,
            "service_per_product": Regional.Routes.SERVICE_PER_PRODUCT, "offers": PurposeOrders.Offers.POLICY.duplicate()}
    return {"policy": MarketPrice.FIXED} if _price_system == null else _price_system.parameters()


func price_info(cid: String, pid: String, day: int, base: float, mid: float, market: Dictionary) -> Dictionary:
    if _regional != null:
        var row := _regional.row(cid, pid)
        var bids := {}
        var ask: Variant = null
        for key in _regional_offers:
            var order: Dictionary = _purpose_book.open[key]
            if order.city == cid and order.pid == pid:
                if order.side == "buy":
                    bids[order.purpose] = _regional_offers[key].duplicate(true)
                else:
                    ask = _regional_offers[key].duplicate(true)
        return row.merged({"registered": not market.is_empty(), "day": day, "mid": row.reference,
            "ask": null if ask == null else ask.price, "ask_order": ask, "bid": null, "bids": bids})
    if _price_system != null:
        return _price_system.info(cid, pid, day, mid, market)
    return {"registered": not market.is_empty(), "reference_only": market.is_empty(), "day": day,
        "base": base, "mid": mid, "bid": mid, "ask": mid, "target": market.get("target"), "qty": market.get("qty"),
        "class": null, "ema": null, "spread": null, "local_target": null, "shortage": null,
        "local_target_reference_only": null}


func price_history(cid: String, pid: String) -> Dictionary:
    if _regional != null:
        if not _markets.get(cid, {}).has(pid):
            return {}
        var history := {}
        var segments: Array = _regional_history.segments
        for index in range(segments.size()):
            var segment: Dictionary = segments[index]
            var value: float = _regional_models[segment.structure].quote_basis(cid, pid).reference
            var last: int = _regional_history.day + 1 if index + 1 == segments.size() else int(segments[index + 1].day)
            for date in range(maxi(segment.day, _registered_since.get(cid, {}).get(pid, 0)), last):
                history[str(date)] = value
        return history
    return {} if _price_system == null else _price_system.get_history(cid, pid)


func price_quote(cid: String, pid: String, mid: float, ask: bool) -> float:
    if _regional != null:
        # The old scalar API cannot express a missing quote or a purpose-specific bid.
        return 0.0
    return mid if _price_system == null else _price_system.get_quote(cid, pid, mid, ask)


func checkpoint(day: int, turn: int, stock: Dictionary, price: Dictionary, funds: Dictionary) -> Dictionary:
    var result := _metadata.duplicate()
    result.merge({"day": day, "turn": turn, "stock": stock.duplicate(true), "price": price.duplicate(true),
        "funds": funds.duplicate(true), "production": _production.snapshot(), "household": _household.snapshot()})
    if _price_system != null:
        result["price_state"] = _price_system.snapshot()
    if _purpose != null:
        result["purpose_state"] = {"day": day, "rows": purpose_snapshot()}
    if _purpose_orders != null:
        result["purpose_orders"] = purpose_order_snapshot()
    if _regional != null:
        result["regional_state"] = regional_signature()
    return result


func prepare_restore(state: Dictionary) -> Dictionary:
    var extra := int(_price_system != null) + int(_purpose != null) + int(_purpose_orders != null) + int(_regional != null)
    if state.size() != _metadata.size() + 7 + extra:
        return failure("invalid trial checkpoint fields")
    for field in _metadata:
        var value: Variant = state.get(field)
        if _metadata[field] is String:
            if not value is String or value != _metadata[field]:
                return failure("incompatible trial checkpoint: " + field)
        elif not integer_valid(value, _metadata[field], _metadata[field]):
            return failure("incompatible trial checkpoint: " + field)
    if not integer_valid(state.get("day"), _metadata.start_day, Production.MAX_DAY - 1) or not integer_valid(state.get("turn"), 0, 0):
        return failure("invalid trial checkpoint day or turn")
    for field in ["stock", "price", "funds", "production", "household"]:
        if not state.get(field) is Dictionary:
            return failure("invalid trial checkpoint data: " + field)
    var validated := _validate_market(state.stock, state.price, state.funds)
    if not validated.ok:
        return validated
    var regional_state := {}
    var reference := state.price as Dictionary
    if _regional != null:
        var stored: Variant = state.get("regional_state")
        if not stored is Dictionary or stored.size() != 2 + int(not _external.is_empty()) or not stored.get("offers") is Dictionary:
            return failure("invalid regional checkpoint fields")
        regional_state = _restore_regional(stored.get("history"), int(state.day), state.price, state.stock)
        if regional_state.is_empty():
            return failure("invalid regional checkpoint structure, price or history")
        reference = regional_state.model.reference_map()
    var price_state := {}
    if _price_system != null:
        price_state = _price_system.prepare_restore(state.get("price_state"), int(state.day), state.price, state.stock)
        if price_state.is_empty():
            return failure("invalid trial checkpoint price state")
    var b := Production.new()
    var restored := b.restore_market(_master, state.production, _metadata.schedule)
    if not restored.ok:
        return restored
    var c := Household.new()
    restored = c.restore(_master, _household_dir, state.household)
    if not restored.ok:
        return restored
    for saved in [b.snapshot(), c.snapshot()]:
        if saved.start_day != _metadata.start_day + 1 or saved.last_day != int(state.day):
            return failure("inconsistent trial checkpoint component date")
    var purpose: PurposeStock
    if _purpose != null:
        purpose = _purpose.restore(state.get("purpose_state"), validated.quantities, int(state.day), _metadata.start_day)
        if purpose == null:
            return failure("invalid trial checkpoint purpose state")
        var planned := _purpose_later_claims(c, reference)
        if not planned.ok:
            return planned
        var next_day := int(state.day) + 1
        purpose.protect(b.purpose_claims(next_day) + planned.claims, b.purpose_base_floor(next_day))
        if not purpose.error.is_empty():
            return failure(purpose.error)
        for cid in purpose.rows:
            for pid in purpose.rows[cid]:
                if purpose.rows[cid][pid].protected != state.purpose_state.rows[cid][pid].protected:
                    return failure("inconsistent trial checkpoint next-day protection")
    var stock := {}
    for cid in _markets:
        stock[cid] = {}
        for pid in sorted_keys(validated.quantities[cid]):
            stock[cid][pid] = _market_fields(cid, pid)
            stock[cid][pid]["qty"] = validated.quantities[cid][pid]
    var result := {"ok": true, "day": int(state.day), "stock": stock, "production": b, "household": c,
        "price": _fixed_price.duplicate(true), "funds": _fixed_funds.duplicate(true)}
    if _price_system != null:
        result.merge({"price": state.price.duplicate(true), "price_state": price_state}, true)
    if _land_transport:
        result.funds = state.funds.duplicate(true)
    if purpose != null:
        result["purpose"] = purpose
    if _purpose_orders != null:
        var sale_stock: PurposeStock = purpose
        if not _external.is_empty():
            var external: Variant = state.regional_state.get("external")
            if not external is Dictionary or not external.get("protection") is Dictionary:
                return failure("missing external protection")
            sale_stock = purpose.fork()
            for city in external.protection:
                if not sale_stock.rows.has(city) or not external.protection[city] is Dictionary:
                    return failure("invalid external city")
                for pid in external.protection[city]:
                    var amount: Variant = external.protection[city][pid]
                    if not sale_stock.rows[city].has(pid) or not PurposeStock.quantity(amount):
                        return failure("invalid external quantity")
                    sale_stock.rows[city][pid].protected = amount
        var orders := _purpose_orders.restore(state.get("purpose_orders"), int(state.day), _metadata.start_day, sale_stock, reference)
        if orders.is_empty():
            return failure("invalid purpose order checkpoint")
        result["purpose_book"] = orders
        if _regional != null:
            var offers: Dictionary = state.regional_state.offers.duplicate(true)
            if not _purpose_orders.verify_regional_offers(orders, regional_state.model, offers):
                return failure("invalid regional checkpoint offers")
            if not _external.is_empty():
                # Rebuild using continuing OPEN keys only. Newly issued rows must trigger independently.
                var prior := orders.duplicate(true)
                prior.day -= 1
                for key in prior.open.keys():
                    if prior.open[key].issued == orders.day:
                        prior.open.erase(key)
                var check := _purpose_orders.prepare(orders.day, prior, purpose, b, c, _services,
                    reference, state.funds, false, regional_state.model, true)
                var saved_external: Dictionary = state.regional_state.external.duplicate(true)
                if not integer_valid(saved_external.get("day"), orders.day, orders.day):
                    return failure("invalid external day")
                saved_external.day = orders.day
                if not check.ok or check.external != saved_external or check.book.open.size() != orders.open.size():
                    return failure("inconsistent external supply")
                for key in orders.open:
                    if not check.book.open.has(key):
                        return failure("invalid external order")
                    check.book.open[key].id = orders.open[key].id
                    check.offers[key].order_id = orders.open[key].id
                if check.book.open != orders.open or check.offers != offers:
                    return failure("inconsistent local order or offer")
                result["external"] = check.external
            result.merge({"regional_model": regional_state.model, "regional_reference": reference,
                "regional_models": regional_state.models, "regional_history": regional_state.history,
                "regional_offers": offers.duplicate(true), "price": state.price.duplicate(true)}, true)
    return result


# Godot 4.3 JSON loses some Float64 low bits. At a depleted market, a
# different rounding direction can change which lot receives a substitute.
# Encode each float once, without a second copy of inventory in the payload.
static func checkpoint_json(state: Dictionary) -> String:
    return JSON.stringify(_encode_floats(state), "", true)


static func read_checkpoint_json(source: String, canonical: bool = false) -> Dictionary:
    var parser := JSON.new()
    if parser.parse(source) != OK or not parser.data is Dictionary:
        return {}
    # MR-1 accepts the exact exporter format so duplicate JSON members cannot
    # be silently overwritten by Godot's dictionary parser.
    if canonical and JSON.stringify(parser.data, "", true) != source.strip_edges():
        return {}
    var state: Variant = _decode_floats(parser.data)
    return state if state is Dictionary else {}


static func _encode_floats(value: Variant) -> Variant:
    if value is Dictionary:
        var result := {}
        for key in value:
            result[key] = _encode_floats(value[key])
        return result
    if value is float:
        var bytes := PackedByteArray()
        bytes.resize(8)
        bytes.encode_double(0, value)
        return {"$float64": bytes.hex_encode()}
    return value


static func _decode_floats(value: Variant) -> Variant:
    if not value is Dictionary:
        return value
    if value.has("$float64"):
        var code: Variant = value["$float64"]
        if value.size() != 1 or not code is String or code.length() != 16 or not code.is_valid_hex_number(false):
            return null
        return code.hex_decode().decode_double(0)
    var result := {}
    for key in value:
        result[key] = _decode_floats(value[key])
    return result


func _validate_market(markets: Dictionary, prices: Dictionary, funds: Dictionary) -> Dictionary:
    if (_price_system == null and _regional == null and not equivalent(_fixed_price, prices)) or (not _land_transport and not equivalent(_fixed_funds, funds)) or markets.size() != _markets.size():
        return failure("invalid trial price, fixed funds or cities")
    var quantities := {}
    for cid in _markets:
        if not markets.get(cid) is Dictionary or (not _land_transport and markets[cid].size() != _markets[cid].size()):
            return failure("invalid market city: " + cid)
        quantities[cid] = {}
        if _land_transport:
            for pid in _markets[cid]:
                if not markets[cid].has(pid):
                    return failure("missing original market: " + cid + ":" + pid)
        for pid in markets[cid]:
            if not _normal.has(pid):
                return failure("unknown market product: " + str(pid))
            var row: Variant = markets[cid].get(pid)
            if not row is Dictionary or row.size() != 4 or not quantity_valid(row.get("qty")):
                return failure("invalid market row: " + cid + ":" + pid)
            var fields := _market_fields(cid, pid)
            for field in fields:
                var expected: float = fields[field]
                var got: Variant = row.get(field)
                if not quantity_valid(got) or not is_equal_approx(got, expected) or absf(got - expected) > ROUNDING_EPSILON:
                    return failure("incompatible market field: %s:%s:%s" % [cid, pid, field])
            quantities[cid][pid] = float(row.qty)
    return {"ok": true, "quantities": quantities}


func _market_fields(cid: String, pid: String) -> Dictionary:
    var n: Dictionary = _nominal[cid][pid]
    return {"target": n.target, "prod": n.base, "cons": n.h}


func register_market(cid: String, pid: String, qty: float, stock: Dictionary, prices: Dictionary) -> void:
    var row := _market_fields(cid, pid)
    row["qty"] = qty
    stock[cid][pid] = row
    prices[cid][pid] = _price_system.register_market(cid, pid, row)


func land_requirements(day: int, prices: Dictionary) -> Dictionary:
    var projection := _household.get_price_projection(prices)
    if not projection.ok:
        return projection
    return {"ok": true, "household": projection.quantities, "deferred": _household.land_repayment(projection),
        "production": _production.get_nominal_projection(), "maintenance": _production.land_maintenance(day),
        "nominal": _nominal}


static func _residual(row: Dictionary) -> float:
    var total: float = row.opening + row.correction
    for field in QUANTITIES:
        if not quantity_valid(row[field]):
            return INF
        var sign := 1.0 if field in ["incoming", "base_output", "processing_output"] else -1.0
        total += sign * row[field]
    if not is_finite(total) or not quantity_valid(row.closing):
        return INF
    return absf(total - row.closing)


static func equivalent(reference: Dictionary, value: Dictionary) -> bool:
    if reference.size() != value.size():
        return false
    for key in reference:
        if reference[key] is Dictionary:
            if not value.get(key) is Dictionary or not equivalent(reference[key], value[key]):
                return false
        elif not quantity_valid(value.get(key)) or absf(reference[key] - value[key]) > ROUNDING_EPSILON:
            return false
    return true


static func sorted_keys(rows: Dictionary) -> Array:
    var keys := rows.keys()
    keys.sort()
    return keys


static func quantity_valid(value: Variant) -> bool:
    return (value is int or value is float) and is_finite(float(value)) and value >= 0.0


static func integer_valid(value: Variant, lower: int, upper: int) -> bool:
    return quantity_valid(value) and value == floorf(value) and value >= lower and value <= upper


static func failure(message: String, errors: Array = []) -> Dictionary:
    return {"ok": false, "error": message, "errors": errors}


class ServiceReader extends Master.ProfileReader:
    const TABLE := "service_requirements"
    const FORMAT := {"service_requirements": [
        "scale_basis:warehouse_cap_300|admin|road_degree|port_level product_id:pid qty_per_scale:positive period_days:positive_int kind:business|public",
        ["scale_basis", "product_id", "kind"]
    ]}

    func load_rules(directory: String) -> Dictionary:
        _init_patterns()
        if not _read_table(directory, TABLE, FORMAT):
            return {}
        if _tables[TABLE].is_empty():
            _invalid(TABLE, "", "scale_basis", "at least one service requirement is required")
        return _tables[TABLE]

    func bad_reference(key: String) -> Dictionary:
        _invalid(TABLE, key, "product_id", "expected a normal market product")
        return errors.back()


func land_dated_requirements(day: int, prices: Dictionary, horizon: int) -> Dictionary:
    if day != _production._state.last_day or not integer_valid(horizon, 1, 10000) or day > 9007199254740991 - horizon:
        return failure("invalid dated land forecast horizon/day")
    var projection := _household.get_price_projection(prices)
    if not projection.ok:
        return projection
    return {"ok": true, "maintenance": _production.land_dated_maintenance(day, horizon),
        "repayment": _household.land_dated_repayment(projection, horizon)}
