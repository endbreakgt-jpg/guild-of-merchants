extends RefCounted
## Observes the completed MR-1 candidate and builds a separate order candidate.

const Local = preload("res://scripts/local_supply.gd")
const Book = preload("res://scripts/purpose_order_book.gd")
const Demand = preload("res://scripts/purpose_order_demand.gd")
const Forecast = preload("res://scripts/purpose_order_forecast.gd")
const Stock = preload("res://scripts/purpose_stock.gd")
const Finance = preload("res://scripts/finance_system.gd")
const Regional = preload("res://scripts/regional_price.gd")
const Offers = preload("res://scripts/regional_price_offers.gd")
const SCHEMA := 4
const REVISION := "mr2_purpose_orders_20261210_v1"
const ORDER_FIELDS := ["city", "purpose", "pid", "side", "open_qty", "payer", "raw", "price", "reason",
    "lead", "window", "source_kind", "source_city", "first_short", "reasons", "small_lot",
    "id", "issued", "updated", "state", "reserved", "delivered"]
const RESERVATION_FIELDS := ["id", "key", "order_id", "city", "purpose", "pid", "payer", "source",
    "created", "eta", "deadline", "quantity", "remaining", "delivered", "released", "state"]

var _demand: Demand
var _roads := Forecast.new()
var _products: Dictionary
var _nominal: Dictionary


func configure(catalog: Dictionary, products: Dictionary, nominal: Dictionary, map: Dictionary) -> bool:
    _demand = Demand.new(catalog.products, nominal)
    _products = products
    _nominal = nominal
    return _roads.configure(map)


func fingerprint(purpose_fingerprint: String) -> String:
    return JSON.stringify([REVISION, purpose_fingerprint, Demand.POLICY], "", true, true).sha256_text()


func prepare(day: int, previous: Dictionary, stock: Stock, production: ProductionSystem,
    household, services: Dictionary, prices: Dictionary, funds: Dictionary, detail: bool, regional: Regional = null, local := false, fail_at := "", merchant_inputs = null) -> Dictionary:
    var planned := _demand.snapshot(day, production, household, services, prices, stock, _roads.horizon)
    if not planned.ok:
        return planned
    var floor_by_date := Forecast.supply_floor(production, day)
    var sources := _roads.sources(stock, _nominal, _products)
    var arrivals := {}
    for reservation in previous.reservations.values():
        if reservation.state == "reserved":
            var group: Array = arrivals.get_or_add(reservation.city, {}).get_or_add(reservation.pid, [])
            group.append(reservation)
    var local_plan := {}
    var initial_sources := sources
    if local:
        local_plan = _local_plan(day, previous, stock, production, household, services, prices, detail, planned, sources, arrivals, fail_at)
        if local_plan.is_empty():
            return {"ok": false, "error": "invalid local supply projection"}
        sources = local_plan.sources
    var intents := {}
    var observations := {}
    var buyers_by_product := {}
    var leads := {}
    var windows := {}
    for city in planned.demand:
        for pid in planned.demand[city]:
            var group: Dictionary = planned.demand[city][pid]
            var market: Dictionary = stock.rows[city].get(pid, {})
            var physical := [floor_by_date[0].get(city, {}).get(pid, 0.0), floor_by_date[1].get(city, {}).get(pid, 0.0)]
            var open := {}
            for purpose in group:
                if previous.open.has(Book.key(city, purpose, pid, "buy")):
                    open[purpose] = true
            var source := _roads.source_for(city, sources.get(pid, {}), _products[pid].size, _demand.fresh(pid), detail)
            var w := _demand.window(pid)
            var receipts: Array = arrivals.get(city, {}).get(pid, [])
            var initial := source
            if local:
                initial = _roads.source_for(city, initial_sources.get(pid, {}), _products[pid].size, _demand.fresh(pid))
            var forecasts: Dictionary = local_plan.projection[city][pid] if local else Forecast.project(group, stock.priority[pid], market, physical, receipts,
                day, source.lead, w, _demand.fresh(pid), open, false, regional != null)
            if forecasts.is_empty():
                return {"ok": false, "error": "invalid purpose forecast: " + city + "/" + pid}
            var control := forecasts
            if detail and local:
                control = Forecast.project(group, stock.priority[pid], market, physical, receipts,
                    day, initial.lead, w, _demand.fresh(pid), open, false, true)
                if control.is_empty():
                    return {"ok": false, "error": "invalid MR3 comparison"}
            elif detail and _has_suppression(group):
                control = Forecast.project(group, stock.priority[pid], market, physical, receipts,
                    day, source.lead, w, _demand.fresh(pid), open, true)
                if control.is_empty():
                    return {"ok": false, "error": "invalid purpose control: " + city + "/" + pid}
            var price: float = prices[city].get(pid, _products[pid].base)
            var small_sum := 0.0
            var small_buyers := 0
            for purpose in forecasts:
                var row: Dictionary = forecasts[purpose]
                var address := Book.key(city, purpose, pid, "buy")
                var reason := "local_coverage"
                if row.raw > Demand.EPSILON:
                    reason = "await_reorder_point" if not row.trigger and not open.has(purpose) else "below_integer_lot"
                if row.qty > 0:
                    reason = "small_lot" if row.small_lot else "replenishment"
                    buyers_by_product.get_or_add(pid, {})[city] = buyers_by_product.get(pid, {}).get(city, 0) + row.qty
                if row.raw > Demand.EPSILON and row.raw < 1.0:
                    small_sum += row.raw
                    small_buyers += 1
                var intent := {"city": city, "purpose": purpose, "pid": pid, "side": "buy", "open_qty": row.qty,
                    "payer": Demand.account(city, purpose), "raw": row.raw, "price": price, "reason": reason,
                    "lead": initial.lead, "window": w, "source_kind": initial.kind, "source_city": initial.city,
                    "first_short": row.first_short, "reasons": row.reasons, "small_lot": row.small_lot}
                intents[address] = intent
                if regional != null and row.qty > 0:
                    leads[address] = [row.lead_deficit, row.lead_requested]
                if not detail:
                    continue
                observations[address] = {"forecast": row, "source": source, "without_suppression_qty": control[purpose].qty,
                    "without_suppression_raw": control[purpose].raw, "without_suppression_demand": control[purpose].requested,
                    "registered": not market.is_empty(), "intent": intent}
            if detail and small_buyers > 1 and small_sum >= 1.0:
                for purpose in forecasts:
                    observations[Book.key(city, purpose, pid, "buy")]["multi_buyer_small_raw"] = small_sum

    var sellers := {}
    for pid in sources:
        for city in sources[pid]:
            var units: int = sources[pid][city].units
            if units <= 0:
                continue
            var address := Book.key(city, "free", pid, "sell")
            var market: Dictionary = stock.rows[city][pid]
            if regional != null and not windows.has(pid):
                windows[pid] = _demand.window(pid)
            if local:
                market = local_plan.stock.rows[city][pid]
            var surplus: float = market.free - market.protected - market.handoff
            intents[address] = {"city": city, "purpose": "free", "pid": pid, "side": "sell", "open_qty": units,
                "payer": Finance.private_account(city), "raw": surplus, "price": prices[city][pid], "reason": "surplus",
                "lead": 0, "window": 0, "source_kind": "seller", "source_city": city,
                "first_short": null, "reasons": ["surplus"], "small_lot": false}
            if detail:
                var reachable := 0
                var blocked := 0
                for buyer in buyers_by_product.get(pid, {}):
                    if buyer == city:
                        continue
                    if _roads.distances[city].has(buyer) and _products[pid].size <= Demand.POLICY.comparison_capacity:
                        reachable += buyers_by_product[pid][buyer]
                    else:
                        blocked += buyers_by_product[pid][buyer]
                sellers[address] = {"reachable_demand": reachable, "blocked_demand": blocked,
                    "same_city_demand": buyers_by_product.get(pid, {}).get(city, 0)}
    var next := Book.evaluate(previous, day, intents)
    if next.is_empty():
        return {"ok": false, "error": "invalid order book day or exhausted ID counter"}
    var result := {"ok": true, "book": next.book}
    if local:
        if merchant_inputs != null:
            merchant_inputs["demand"] = planned
        result["external"] = local_plan.state
        result["projection_days"] = local_plan.days
    if regional != null:
        var offers := Offers.build(next.book, regional, leads, windows)
        if offers.size() != next.book.open.size():
            return {"ok": false, "error": "invalid regional offers"}
        result["offers"] = offers
    if detail:
        var budgets := budget_diagnostics(next.book.open, funds, result.get("offers", {}))
        for address in observations:
            var item: Dictionary = observations[address]
            var units: int = item.source.adjacent_units + item.source.remote_units
            var lot: int = floori(float(Demand.POLICY.comparison_capacity) / _products[item.intent.pid].size)
            var single: int = budgets.orders.get(address, 0)
            var per_seller := {}
            for seller in item.source.units_by_source:
                per_seller[seller] = mini(mini(single, item.source.units_by_source[seller]), lot)
            item.merge({"finance_limit": single, "alternative_sources_limit": mini(item.intent.open_qty, units),
                "reference_trip_limit": per_seller.get(item.source.city, 0), "per_seller_limits": per_seller,
                "same_city_sale": intents.has(Book.key(item.intent.city, "free", item.intent.pid, "sell"))})
        result["observation"] = {"buy": observations, "sell": sellers, "budget": budgets.accounts,
            "events": next.events, "suppression": planned.suppression, "book": next.book.duplicate(true)}
        if local:
            result.observation["local_trace"] = local_plan.trace
            result.observation.suppression = local_plan.suppression
    return result


func verify_regional_offers(book: Dictionary, regional: Regional, offers: Dictionary) -> bool:
    if offers.size() != book.open.size():
        return false
    var leads := {}
    var windows := {}
    for key in book.open:
        var row: Dictionary = book.open[key]
        if not offers.get(key) is Dictionary:
            return false
        if row.side == "sell":
            windows[row.pid] = _demand.window(row.pid)
        else:
            leads[key] = [offers[key].get("lead_deficit"), offers[key].get("lead_requested")]
    var expected := Offers.build(book, regional, leads, windows)
    if expected.size() != offers.size():
        return false
    for key in expected:
        var normalized: Dictionary = offers[key].duplicate()
        for field in ["order_id", "day", "quantity"]:
            if not _integer(normalized.get(field), expected[key][field], expected[key][field]):
                return false
            normalized[field] = int(normalized[field])
        if normalized != expected[key]:
            return false
        offers[key] = normalized
    return true


static func _has_suppression(group: Dictionary) -> bool:
    for entries in group.values():
        for row in entries:
            if row.qty < row.nominal:
                return true
    return false


static func budget_diagnostics(open: Dictionary, funds: Dictionary, offers: Dictionary = {}) -> Dictionary:
    var accounts := {}
    var limits := {}
    for address in open:
        var row: Dictionary = open[address]
        if row.side != "buy":
            continue
        var kind := "public" if row.payer[0] == "city_public" else "private"
        var available: float = funds[kind][row.city]
        var unit_price: float = offers[address].price if offers.has(address) else row.price
        var cost: float = row.open_qty * unit_price
        var key := "/".join(row.payer)
        var aggregate: Dictionary = accounts.get_or_add(key, {"available": available, "wanted": 0.0, "shortfall": 0.0})
        aggregate.wanted += cost
        aggregate.shortfall = maxf(0.0, aggregate.wanted - available)
        limits[address] = Finance.affordable_quantity(available, 0, unit_price, row.open_qty)
    return {"accounts": accounts, "orders": limits}


static func _integer(value: Variant, lower: int, upper: int) -> bool:
    return Stock.quantity(value) and value >= lower and value <= upper and floor(value) == value


static func _fields(value: Variant, required: Array) -> bool:
    if not value is Dictionary or value.size() != required.size():
        return false
    for field in required:
        if not value.has(field):
            return false
    return true


func restore(value: Variant, day: int, first: int, stock: Stock, prices: Dictionary) -> Dictionary:
    if not _fields(value, ["day", "next_order", "next_reservation", "open", "reservations"]) or not _integer(value.get("day"), day, day) \
            or not _integer(value.get("next_order"), 1, Forecast.MAX_QUANTITY) \
            or not _integer(value.get("next_reservation"), 1, Forecast.MAX_QUANTITY) \
            or not value.get("open") is Dictionary or not value.get("reservations") is Dictionary:
        return {}
    var ids := {}
    var order_keys := {}
    var result: Dictionary = value.duplicate(true)
    for name in ["day", "next_order", "next_reservation"]:
        result[name] = int(result[name])
    for address in result.open:
        var row: Variant = result.open[address]
        if not _fields(row, ORDER_FIELDS) or not _address_valid(address, row, stock) \
                or row.get("state") != "open" or not _integer(row.get("id"), 1, result.next_order - 1) \
                or not _integer(row.get("issued"), first, day) or not _integer(row.get("updated"), day, day) \
                or not _integer(row.get("open_qty"), 1, Forecast.MAX_QUANTITY) \
                or not _integer(row.get("delivered"), 0, Forecast.MAX_QUANTITY) \
                or not _integer(row.get("reserved"), 0, Forecast.MAX_QUANTITY):
            return {}
        var id := int(row.id)
        if ids.has(id) or not _valid_observed_order(row, stock, prices, day):
            return {}
        ids[id] = true
        order_keys[id] = address
        for field in ["id", "issued", "updated", "open_qty", "delivered", "reserved", "lead", "window"]:
            row[field] = int(row[field])
        if row.first_short != null:
            row.first_short = int(row.first_short)
    var reserved := {}
    for id in result.reservations:
        var row: Variant = result.reservations[id]
        if not _fields(row, RESERVATION_FIELDS) or not _valid_reservation(id, row, result, stock, first, day):
            return {}
        row.merge({"side": "buy"})
        var order_id := int(row.order_id)
        if not _address_valid(row.key, row, stock) or order_keys.get(order_id, row.key) != row.key:
            return {}
        row.erase("side")
        order_keys[order_id] = row.key
        for name in ["id", "order_id", "created", "deadline", "quantity", "remaining", "delivered", "released"]:
            row[name] = int(row[name])
        if row.eta != null:
            row.eta = int(row.eta)
        reserved[row.key] = reserved.get(row.key, 0) + row.remaining
    for address in result.open:
        if result.open[address].reserved != reserved.get(address, 0):
            return {}
    return result


func _address_valid(address, row: Dictionary, stock: Stock) -> bool:
    for field in ["city", "pid", "purpose", "side"]:
        if not row.get(field) is String:
            return false
    if not stock.rows.has(row.city) or not _products.has(row.pid):
        return false
    if not address is String or address != Book.key(row.city, row.purpose, row.pid, row.side) \
            or not row.get("payer") is Array or row.payer != Demand.account(row.city, row.purpose):
        return false
    if row.side == "sell":
        return row.purpose == "free" and stock.rows[row.city].has(row.pid)
    return row.side == "buy" and stock.eligible(row.city, row.pid, row.purpose)


func _valid_observed_order(row: Dictionary, stock: Stock, prices: Dictionary, day: int) -> bool:
    if not Stock.quantity(row.get("raw")) or row.raw > Forecast.MAX_QUANTITY \
            or not Stock.quantity(row.get("price")) or row.price != prices[row.city].get(row.pid, _products[row.pid].base) \
            or not row.get("reason") is String or not row.get("reasons") is Array or not row.get("small_lot") is bool \
            or not row.get("source_city") is String or not row.get("source_kind") is String:
        return false
    if row.side == "sell":
        var market: Dictionary = stock.rows[row.city][row.pid]
        return (row.open_qty == stock.view(row.city, row.pid).purchase_limit
            and row.raw == market.free - market.protected - market.handoff and row.source_kind == "seller"
            and row.source_city == row.city and row.lead == 0 and row.window == 0 and not row.small_lot
            and row.first_short == null and row.reasons == ["surplus"] and row.reason == "surplus")
    if not _integer(row.get("lead"), 1, _roads.horizon) or row.get("window") != _demand.window(row.pid) \
            or row.first_short == null or not _integer(row.first_short, day + 1, day + row.lead + row.window) \
            or not row.get("source_city") is String or not row.get("source_kind") in ["actual", "structural", "unknown"]:
        return false
    if row.source_kind == "unknown":
        if not row.source_city.is_empty() or row.lead != (2 if _demand.fresh(row.pid) else 5):
            return false
    elif row.source_city == row.city or not _roads.distances[row.city].has(row.source_city) \
            or row.lead != _roads.distances[row.city][row.source_city] + Demand.POLICY.handling_days:
        return false
    var reasons := {}
    for entry in row.reasons:
        if not entry in ["household", "deferred", "processing", "supplement", "maintenance_remaining", "maintenance_due", "service"] or reasons.has(entry):
            return false
        reasons[entry] = true
    if reasons.is_empty():
        return false
    if row.small_lot:
        return row.open_qty == 1 and row.raw > 0.0 and row.raw < 1.0 and not _demand.fresh(row.pid) and row.reason == "small_lot"
    return row.open_qty <= floori(row.raw) and row.reason == "replenishment"


func _valid_reservation(id, row: Dictionary, book: Dictionary, stock: Stock, first: int, day: int) -> bool:
    if not id is String or not _integer(row.get("id"), 1, book.next_reservation - 1) or id != str(int(row.id)) \
            or not _integer(row.get("order_id"), 1, book.next_order - 1) \
            or not _integer(row.get("created"), first, day) or not _integer(row.get("deadline"), int(row.created), Demand.MAX_DAY) \
            or (row.get("eta") != null and not _integer(row.eta, int(row.created), int(row.deadline))) \
            or not _integer(row.get("quantity"), 1, Forecast.MAX_QUANTITY) \
            or not row.get("source") is String or not stock.rows.get(row.source, {}).has(row.get("pid")) \
            or not row.get("city") is String or row.source == row.city or not _roads.distances[row.source].has(row.city):
        return false
    for field in ["remaining", "delivered", "released"]:
        if not _integer(row.get(field), 0, int(row.quantity)):
            return false
    if row.remaining + row.delivered + row.released != row.quantity:
        return false
    match row.get("state"):
        "reserved":
            return row.remaining > 0 and row.released == 0
        "fulfilled":
            return row.remaining == 0 and row.released == 0
        "expired", "cancelled":
            return row.remaining == 0 and row.released > 0 and (row.state != "expired" or day > row.deadline)
    return false


func _local_plan(day: int, previous: Dictionary, stock: Stock, production: ProductionSystem,
        household, services: Dictionary, prices: Dictionary, detail: bool, planned: Dictionary,
        sources: Dictionary, arrivals: Dictionary, fail_at: String) -> Dictionary:
    var export_stock: Stock = stock.fork()
    var simulations := {}
    var terms := {}
    var maintenance: Dictionary = production.snapshot().maintenance
    for city in planned.demand:
        var sim := Local.new()
        simulations[city] = sim
        terms[city] = {}
        for pid in planned.demand[city]:
            var source := _roads.source_for(city, sources.get(pid, {}), _products[pid].size, _demand.fresh(pid))
            var open := {}
            for purpose in planned.demand[city][pid]:
                if previous.open.has(Book.key(city, purpose, pid, "buy")):
                    open[purpose] = true
            terms[city][pid] = {"lead": source.lead, "window": _demand.window(pid), "fresh": _demand.fresh(pid),
                "open": open, "kind": source.kind, "city": source.city}
        if not sim.configure(city, production._model, maintenance, planned.demand[city], stock.rows[city],
                stock.priority, arrivals.get(city, {}), day, terms[city], detail):
            return {}
        sim.advance(sim.horizon)
        if fail_at == "forecast":
            return {}
        sim.protect(export_stock.rows[city])
    if fail_at == "external":
        return {}
    var adjusted := _demand.adjusted(planned.demand, production._model, export_stock)
    if not adjusted.ok:
        return {}
    var final := _roads.sources(export_stock, _nominal, _products)
    var projection := {}
    var state := {"day": day, "protection": {}, "sources": {}}
    var traces := {}
    var days := {}
    for city in simulations:
        var sim: Local = simulations[city]
        projection[city] = sim.project(day, adjusted.demand[city], terms[city], stock.rows[city])
        days[city] = sim.elapsed
        if projection[city].is_empty():
            return {}
        state.protection[city] = {}
        state.sources[city] = {}
        for pid in export_stock.rows[city]:
            var protected: float = export_stock.rows[city][pid].protected
            if protected > stock.rows[city][pid].protected:
                state.protection[city][pid] = protected
        for pid in terms[city]:
            var t: Dictionary = terms[city][pid]
            var end := _roads.source_for(city, final.get(pid, {}), _products[pid].size, t.fresh)
            if end.kind != t.kind or end.city != t.city:
                state.sources[city][pid] = [t.kind, t.city, str(t.lead), end.kind, end.city, str(end.lead)]
        if detail:
            traces[city] = {"normal": sim.horizon, "days": sim.elapsed, "trace": sim.trace}
    return {"stock": export_stock, "sources": final, "projection": projection, "state": state,
        "trace": traces, "days": days, "suppression": adjusted.suppression}
