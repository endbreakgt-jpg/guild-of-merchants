extends RefCounted
## Read-only demand derived from completed production and household candidates.

const Stock = preload("res://scripts/purpose_stock.gd")
const Finance = preload("res://scripts/finance_system.gd")
const MODE := "purpose_orders_v1"
const POLICY := {"fresh_days": 2, "preserved_days": 7, "maintenance_days": 21,
    "processing_days": 10, "other_days": 7, "small_days": 90,
    "saturation_start": 1.0, "saturation_end": 2.0, "handling_days": 1, "comparison_capacity": 30}
const EPSILON := 0.000000001
const MAX_DAY := 9007199254740990

var _products: Dictionary
var _nominal: Dictionary


func _init(products: Dictionary = {}, nominal: Dictionary = {}) -> void:
    _products = products
    _nominal = nominal


func window(pid: String) -> int:
    var product: Dictionary = _products[pid]
    if product.decay_review == "H":
        return POLICY.fresh_days
    if product.decay_review == "P":
        return POLICY.preserved_days
    if product.processing_input:
        return POLICY.processing_days
    if not product.household_candidate and (product.business_requirement or product.public_or_service_requirement):
        return POLICY.maintenance_days
    return POLICY.other_days


func fresh(pid: String) -> bool:
    return _products[pid].decay_review == "H"


static func account(city: String, purpose: String) -> Array:
    return Finance.public_account(city) if purpose == "public" else Finance.private_account(city)


static func suppression(surplus: float, rate: float, days: int) -> float:
    if rate <= 0.0:
        return 1.0
    return clampf(POLICY.saturation_end - surplus / (rate * days), 0.0, 1.0)


func snapshot(day: int, production: ProductionSystem, household, services: Dictionary,
    prices: Dictionary, stock: Stock, horizon: int) -> Dictionary:
    if horizon < 1 or day > MAX_DAY - horizon:
        return {"ok": false, "error": "purpose order forecast date out of range"}
    var projection: Dictionary = household.get_price_projection(prices)
    if not projection.ok:
        return projection
    var deferred: Dictionary = household.land_dated_repayment(projection, horizon)
    var demand := {}
    var reductions := {}
    # The compiled production model is immutable. Only the maintenance snapshot
    # is carried into the forecast; none of these rows feeds back into B or C.
    var model: Dictionary = production._model
    var maintenance: Dictionary = production.snapshot().maintenance
    for id in model.maintenance:
        var rule: Dictionary = model.maintenance[id]
        var cycle: Dictionary = maintenance[id]
        var purpose: String = "industry:" + rule.placement
        var first: int = cycle.next_due_day - day
        if cycle.cycle_started and first > 1:
            _add(demand, rule.city_id, rule.product_id, purpose, 0, 1, "maintenance_remaining",
                cycle.cycle_required - cycle.cycle_fulfilled)
        for offset in range(first, horizon + 1, int(rule.period)):
            _add(demand, rule.city_id, rule.product_id, purpose, 0, offset, "maintenance_due", rule.quantity)
    for id in model.base:
        var base: Dictionary = model.base[id]
        for pid in base.supplements:
            _add(demand, base.city_id, pid, "industry:" + id, 1, 0, "supplement", base.supplements[pid])
    _processing(model, stock, demand, reductions)
    for city in projection.quantities:
        for pid in projection.quantities[city]:
            _add(demand, city, pid, "household", 3, 0, "household", projection.quantities[city][pid])
    for city in deferred:
        for pid in deferred[city]:
            for offset in deferred[city][pid]:
                _add(demand, city, pid, "household", 3, int(offset), "deferred", deferred[city][pid][offset])
    for city in services:
        for pid in services[city]:
            for service in services[city][pid]:
                _add(demand, city, pid, service.kind, 4, 0, "service", service.desired)
    for city in demand:
        for pid in demand[city]:
            if not _products.has(pid):
                return {"ok": false, "error": "noncirculating purpose order demand: " + pid}
            for purpose in demand[city][pid]:
                if not stock.eligible(city, pid, purpose):
                    return {"ok": false, "error": "invalid purpose order buyer: " + city + "/" + purpose + "/" + pid}
    return {"ok": true, "demand": demand, "suppression": reductions}


static func _add(demand: Dictionary, city: String, pid: String, purpose: String,
    stage: int, offset: int, reason: String, qty: float, factor: float = 1.0) -> void:
    if qty <= 0.0:
        return
    var entries: Array = demand.get_or_add(city, {}).get_or_add(pid, {}).get_or_add(purpose, [])
    entries.append({"stage": stage, "offset": offset, "reason": reason, "nominal": qty, "qty": qty * factor})


# Nominal rows, buyer keys and stage order cannot change with surplus.
# Replace only processing entries, without writing through to the template.
func adjusted(template: Dictionary, model: Dictionary, stock: Stock, only := "") -> Dictionary:
    var dynamic := {}
    var reductions := {}
    _processing(model, stock, dynamic, reductions, only)
    var demand := template.duplicate()
    for c in dynamic:
        demand[c] = template[c].duplicate(true)
        for pid in dynamic[c]:
            for buyer in dynamic[c][pid]:
                var rows: Array = demand[c][pid][buyer]
                var cursor := 0
                for i in rows.size():
                    if rows[i].stage == 2:
                        rows[i] = dynamic[c][pid][buyer][cursor]
                        cursor += 1
    return {"ok": true, "demand": demand, "suppression": reductions}


func _processing(model: Dictionary, stock: Stock, demand: Dictionary, reductions: Dictionary, only := "") -> void:
    for id in model.recipes:
        var recipe: Dictionary = model.recipes[id]
        if recipe.nominal <= 0.0 or (only != "" and recipe.city_id != only):
            continue
        var city: String = recipe.city_id
        var product: String = recipe.product_id
        var physical: Dictionary = stock.rows.get(city, {}).get(product, {})
        var surplus := maxf(0.0, physical.get("free", 0.0) - physical.get("protected", 0.0) - physical.get("handoff", 0.0))
        var rate: float = _nominal[city][product].s
        var interval := window(product)
        var factor := suppression(surplus, rate, interval)
        var inputs := {}
        for pid in recipe.inputs:
            var qty: float = recipe.nominal * recipe.inputs[pid]
            inputs[pid] = {"nominal": qty, "planned": qty * factor}
            _add(demand, city, pid, "industry:" + recipe.placement, 2, 0, "processing", qty, factor)
        if factor < 1.0:
            reductions[id] = {"city": city, "purpose": "industry:" + recipe.placement, "product": product,
                "surplus": surplus, "rate": rate, "window": interval, "factor": factor, "inputs": inputs}
