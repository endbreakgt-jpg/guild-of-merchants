extends RefCounted
class_name ProductionSystem

const PurposeStock = preload("res://scripts/purpose_stock.gd")
const Master = preload("res://scripts/economy_master.gd")
const STATE_SCHEMA := 1
const MARKET_SCHEDULES := ["phased_v1", "synchronized_v1"]
const POLICY := {
    "id": "production_v1", "revision": 1, "minimum_equipment": 0.5,
    "self_supply": {
        "AGRICULTURE": 0.8, "LIVESTOCK": 0.7, "FORESTRY": 0.8, "HUNTING": 0.9,
        "FISHERY": 0.8, "MINING": 0.6, "QUARRYING": 0.7, "SALT": 0.6
    }
}
const BALANCE_EPSILON := 0.000001
const ROUNDING_EPSILON := 0.000000001
# JSON numbers must hold day indices exactly, including the next deadline.
const MAX_DAY := 9007199254740991
const FLOW_SIGNS := {
    "incoming": 1.0, "maintenance_used": -1.0, "supplement_used": -1.0,
    "base_output": 1.0, "processing_input": -1.0, "processing_output": 1.0
}

var _model: Dictionary = {}
var _state: Dictionary = {}


func configure(master: Master, start_day: Variant, initial_stock: Dictionary) -> Dictionary:
    return _configure(master, start_day, initial_stock, "")


func configure_market(master: Master, start_day: Variant, schedule: String) -> Dictionary:
    if not schedule in MARKET_SCHEDULES:
        return _error("unknown market maintenance schedule")
    return _configure(master, start_day, {}, schedule)


func _configure(master: Master, start_day: Variant, initial_stock: Dictionary, schedule: String) -> Dictionary:
    if not _integer(start_day, 0, MAX_DAY - 1):
        return _error("invalid start day")
    var model := _compile(master)
    if model.has("error"):
        return model
    var stock := _normalize_stock(initial_stock, model)
    if not stock.ok:
        return stock
    var maintenance := {}
    for id in model.maintenance:
        var rule: Dictionary = model.maintenance[id]
        if rule.period > MAX_DAY - int(start_day):
            return _error("first deadline out of range: " + id)
        maintenance[id] = {
            "next_due_day": _first_due(model, rule, int(start_day), schedule), "cycle_started": false,
            "cycle_required": rule.quantity, "cycle_fulfilled": 0.0
        }
    _model = model
    _state = {
        "schema_version": STATE_SCHEMA, "policy_id": POLICY.id, "policy_revision": POLICY.revision,
        "profile_id": model.profile_id, "profile_schema": model.profile_schema,
        "catalog_fingerprint": model.fingerprint, "start_day": int(start_day),
        "last_day": int(start_day) - 1, "maintenance": maintenance
    }
    if schedule.is_empty():
        _state["stock"] = stock.value
    else:
        _state["schedule"] = schedule
    return {"ok": true}


func get_nominal_projection() -> Dictionary:
    return _model.get("nominal", {}).duplicate(true)


func get_stock() -> Dictionary:
    return _state.get("stock", {}).duplicate(true)


func snapshot() -> Dictionary:
    return _state.duplicate(true)


func restore(master: Master, state: Dictionary) -> Dictionary:
    return _restore(master, state, "")


func restore_market(master: Master, state: Dictionary, schedule: String) -> Dictionary:
    if not schedule in MARKET_SCHEDULES:
        return _error("unknown market maintenance schedule")
    return _restore(master, state, schedule)


func _restore(master: Master, state: Dictionary, schedule: String) -> Dictionary:
    var model := _compile(master)
    if model.has("error"):
        return model
    var keys := [
        "schema_version", "policy_id", "policy_revision", "profile_id", "profile_schema",
        "catalog_fingerprint", "start_day", "last_day", "maintenance",
        "stock" if schedule.is_empty() else "schedule"
    ]
    if not _same_keys(state, keys):
        return _error("invalid state fields")
    if not schedule.is_empty() and (not state.schedule is String or state.schedule != schedule):
        return _error("incompatible maintenance schedule")
    if not _integer(state.schema_version, STATE_SCHEMA, STATE_SCHEMA) or not _integer(
        state.profile_schema, model.profile_schema, model.profile_schema
    ) or not _integer(state.policy_revision, POLICY.revision, POLICY.revision):
        return _error("incompatible state, catalog or policy revision")
    if (not state.profile_id is String or state.profile_id != model.profile_id
        or not state.policy_id is String or state.policy_id != POLICY.id
        or not state.catalog_fingerprint is String or state.catalog_fingerprint != model.fingerprint):
        return _error("incompatible profile, catalog fingerprint or policy")
    if not _integer(state.start_day, 0, MAX_DAY - 1) or not _integer(state.last_day, int(state.start_day) - 1, MAX_DAY - 1):
        return _error("invalid state days")
    var start_day := int(state.start_day)
    var last_day := int(state.last_day)
    var stock := _normalize_stock(state.get("stock", {}), model)
    if not stock.ok:
        return stock
    if not state.maintenance is Dictionary or not _same_keys(state.maintenance, model.maintenance.keys()):
        return _error("missing or unknown maintenance keys")

    var maintenance := {}
    for id in model.maintenance:
        var rule: Dictionary = model.maintenance[id]
        var row: Variant = state.maintenance[id]
        if not row is Dictionary or not _same_keys(row, ["next_due_day", "cycle_started", "cycle_required", "cycle_fulfilled"]):
            return _error("invalid maintenance fields: " + id)
        var period := int(rule.period)
        if period > MAX_DAY - start_day:
            return _error("first deadline out of range: " + id)
        var first_due := _first_due(model, rule, start_day, schedule)
        var started := last_day >= first_due
        var next_due := first_due
        if started:
            var cycle_start := last_day - (last_day - first_due) % period
            if period > MAX_DAY - cycle_start:
                return _error("next deadline out of range: " + id)
            next_due = cycle_start + period
        if not _integer(row.next_due_day, next_due, next_due) or not row.cycle_started is bool or row.cycle_started != started:
            return _error("invalid maintenance cycle: " + id)
        if not _quantity(row.cycle_required) or not _quantity(row.cycle_fulfilled):
            return _error("invalid maintenance quantities: " + id)
        var required := float(rule.quantity)
        var fulfilled := float(row.cycle_fulfilled)
        # Full-precision Godot JSON can still round the final bit on parse.
        if absf(float(row.cycle_required) - required) > required * 0.00000000000001:
            return _error("invalid maintenance requirement: " + id)
        if fulfilled > float(row.cycle_required):
            return _error("maintenance fulfillment exceeds requirement: " + id)
        fulfilled = minf(fulfilled, required)
        if not started and fulfilled != 0.0:
            return _error("maintenance supplied before first deadline: " + id)
        maintenance[id] = {
            "next_due_day": next_due, "cycle_started": started,
            "cycle_required": required, "cycle_fulfilled": fulfilled
        }

    var restored := state.duplicate(true)
    restored["schema_version"] = STATE_SCHEMA
    restored["profile_schema"] = model.profile_schema
    restored["policy_revision"] = POLICY.revision
    restored["start_day"] = start_day
    restored["last_day"] = last_day
    if schedule.is_empty():
        restored["stock"] = stock.value
    restored["maintenance"] = maintenance
    _model = model
    _state = restored
    return {"ok": true}


func step_day(day: Variant, incoming: Dictionary = {}) -> Dictionary:
    if not _state.has("stock"):
        return _error("standalone production is not configured")
    return _run_day(day, _state.stock, incoming)


# The candidate shares only immutable definitions and starts from a separate state root.
func prepare_market_day(day: Variant, opening: Dictionary, incoming: Dictionary = {},
    purpose: PurposeStock = null, later: Array = []) -> Dictionary:
    if not _state.has("schedule"):
        return _error("market production is not configured")
    var quantities := _normalize_stock(opening, _model)
    if not quantities.ok:
        return quantities
    var candidate = get_script().new()
    candidate._model = _model
    candidate._state = _state.duplicate()
    var report: Dictionary = candidate._run_day(day, quantities.value, incoming, purpose, later)
    if not report.ok:
        return report
    return {"ok": true, "candidate": candidate, "report": report}


func _run_day(day: Variant, opening: Dictionary, incoming: Dictionary,
    purpose: PurposeStock = null, later: Array = []) -> Dictionary:
    if not _integer(day, _state.last_day + 1, _state.last_day + 1) or int(day) >= MAX_DAY:
        return _error("expected the next production day")
    var normalized := _normalize_stock(incoming, _model)
    if not normalized.ok:
        return normalized
    var ledger := Ledger.new(opening)
    if not ledger.apply("incoming", normalized.value):
        return _error(ledger.error)
    var maintenance: Dictionary = _state.maintenance.duplicate(true)
    var result := {
        "ok": true, "day": int(day), "maintenance": {}, "supplements": {}, "base": {}, "recipes": {}, "equipment": {}
    }
    if purpose != null and not purpose.allocate(purpose_claims(int(day)) + later, 0):
        return _error(purpose.error)
    var maintenance_error := _maintain(int(day), maintenance, ledger, result, purpose)
    if not maintenance_error.is_empty():
        return _error(maintenance_error)
    if purpose == null:
        if not _produce_base(ledger, result) or not _produce_processing(ledger, result):
            return _error(ledger.error)
    else:
        var claims := purpose_claims(int(day), result.equipment) + later
        if (not purpose.allocate(claims, 1) or not _produce_base(ledger, result, purpose)
                or not purpose.allocate(claims, 2) or not _produce_processing(ledger, result, purpose)):
            return _error(purpose.error if not purpose.error.is_empty() else ledger.error)
    if not ledger.reconcile():
        return _error(ledger.error)
    _state["last_day"] = int(day)
    if _state.has("stock"):
        _state["stock"] = ledger.stock
    else:
        result["closing_stock"] = ledger.stock
    _state["maintenance"] = maintenance
    result["flows"] = ledger.flows
    result["world"] = ledger.world
    return result


func _maintain(day: int, maintenance: Dictionary, ledger: Ledger, result: Dictionary,
    purpose: PurposeStock = null) -> String:
    var claims := {}
    for id in _model.maintenance:
        var rule: Dictionary = _model.maintenance[id]
        var state: Dictionary = maintenance[id]
        var expired := 0.0
        if day == state.next_due_day:
            if rule.period > MAX_DAY - day:
                return "next deadline out of range: " + id
            if state.cycle_started:
                expired = state.cycle_required - state.cycle_fulfilled
            state.cycle_started = true
            state.next_due_day = day + int(rule.period)
            state.cycle_fulfilled = 0.0
        var claim := 0.0
        if state.cycle_started:
            claim = state.cycle_required - state.cycle_fulfilled
        claims[id] = {"city_id": rule.city_id, "products": {rule.product_id: claim}}
        result.maintenance[id] = {"desired": claim, "expired": expired}

    var ratios := _allocation_ratios(claims, ledger) if purpose == null else {}
    if not ledger.error.is_empty():
        return ledger.error
    var used := {}
    for placement in _model.placements:
        result.equipment[placement] = 1.0
    for id in _model.maintenance:
        var rule: Dictionary = _model.maintenance[id]
        var state: Dictionary = maintenance[id]
        var row: Dictionary = result.maintenance[id]
        var actual: float = row.desired * _ratio(ratios, rule.city_id, rule.product_id)
        if purpose != null:
            var key: String = "industry:" + rule.placement
            actual = minf(row.desired, purpose.available(rule.city_id, rule.product_id, key))
            if not purpose.use(rule.city_id, rule.product_id, key, actual, day):
                return purpose.error
        state.cycle_fulfilled = minf(state.cycle_required, state.cycle_fulfilled + actual)
        var fulfillment := 1.0
        if state.cycle_started:
            fulfillment = state.cycle_fulfilled / state.cycle_required
        var factor: float = POLICY.minimum_equipment + (1.0 - POLICY.minimum_equipment) * fulfillment
        result.equipment[rule.placement] = minf(result.equipment[rule.placement], factor)
        row.merge(state)
        row.merge({
            "allocated": actual, "used": actual, "unmet": row.desired - actual,
            "remaining": state.cycle_required - state.cycle_fulfilled if state.cycle_started else 0.0,
            "fulfillment": fulfillment, "nominal_daily": rule.daily
        })
        _accumulate(used, rule.city_id, rule.product_id, actual)
    ledger.apply("maintenance_used", used)
    return ledger.error


func _produce_base(ledger: Ledger, result: Dictionary, purpose: PurposeStock = null) -> bool:
    var claims := {}
    for id in _model.base:
        var base: Dictionary = _model.base[id]
        var products := {}
        for pid in base.supplements:
            products[pid] = base.supplements[pid] * result.equipment[id]
        claims[id] = {"city_id": base.city_id, "products": products, "placement": id}
    var ratios := _allocation_ratios(claims, ledger) if purpose == null else _purpose_ratios(claims, purpose)
    if not ledger.error.is_empty():
        return false

    var used := {}
    var output := {}
    for id in _model.base:
        var base: Dictionary = _model.base[id]
        var desired: Dictionary = claims[id].products
        var allocation := _allocate(desired, ratios if purpose == null else ratios[id], base.city_id)
        for pid in desired:
            var consumed: float = desired[pid] * allocation.factor
            if purpose != null and not purpose.use(base.city_id, pid, "industry:" + id, consumed, result.day):
                return false
            _accumulate(used, base.city_id, pid, consumed)
            result.supplements[id + ":" + pid + ":supplement"] = {
                "nominal_daily": base.supplements[pid], "desired": desired[pid],
                "allocated": allocation.products[pid], "used": consumed,
                "unused": maxf(0.0, allocation.products[pid] - consumed), "unmet": maxf(0.0, desired[pid] - consumed)
            }
        var equipment: float = result.equipment[id]
        var rate: float = equipment * (base.self_supply + (1.0 - base.self_supply) * allocation.factor)
        var actual := {}
        for pid in base.outputs:
            actual[pid] = base.outputs[pid] * rate
            _accumulate(output, base.city_id, pid, actual[pid])
        result.base[id] = {
            "equipment": equipment, "supplement_fraction": allocation.factor, "rate": rate,
            "nominal_outputs": base.outputs.duplicate(), "outputs": actual
        }
    return (ledger.apply("supplement_used", used) and ledger.apply("base_output", output)
        and (purpose == null or purpose.produce(output)))


func _produce_processing(ledger: Ledger, result: Dictionary, purpose: PurposeStock = null) -> bool:
    var claims := {}
    for id in _model.recipes:
        var recipe: Dictionary = _model.recipes[id]
        var desired: float = recipe.nominal * result.equipment[recipe.placement]
        var products := {}
        for pid in recipe.inputs:
            products[pid] = desired * recipe.inputs[pid]
        claims[id] = {"city_id": recipe.city_id, "products": products, "output": desired,
            "placement": recipe.placement}
    var ratios := _allocation_ratios(claims, ledger) if purpose == null else _purpose_ratios(claims, purpose)
    if not ledger.error.is_empty():
        return false
    var used := {}
    var output := {}
    for id in _model.recipes:
        var recipe: Dictionary = _model.recipes[id]
        var desired: Dictionary = claims[id].products
        var allocation := _allocate(desired, ratios if purpose == null else ratios[recipe.placement], recipe.city_id)
        var actual: float = claims[id].output * allocation.factor
        var inputs := {}
        for pid in recipe.inputs:
            var consumed: float = actual * recipe.inputs[pid]
            if purpose != null and not purpose.use(recipe.city_id, pid, "industry:" + str(recipe.placement), consumed, result.day):
                return false
            _accumulate(used, recipe.city_id, pid, consumed)
            inputs[pid] = {
                "nominal": recipe.nominal * recipe.inputs[pid], "desired": desired[pid],
                "allocated": allocation.products[pid], "used": consumed,
                "unused": maxf(0.0, allocation.products[pid] - consumed), "unmet": maxf(0.0, desired[pid] - consumed)
            }
        _accumulate(output, recipe.city_id, recipe.product_id, actual)
        result.recipes[id] = {
            "equipment": result.equipment[recipe.placement], "share_pct": recipe.share_pct,
            "nominal": recipe.nominal, "desired": claims[id].output, "output": actual,
            "input_fraction": allocation.factor, "product_id": recipe.product_id, "inputs": inputs
        }
    return (ledger.apply("processing_input", used) and ledger.apply("processing_output", output)
        and (purpose == null or purpose.produce(output)))


static func _purpose_ratios(claims: Dictionary, purpose: PurposeStock) -> Dictionary:
    var result := {}
    for claim in claims.values():
        var totals: Dictionary = result.get_or_add(claim.placement, {})
        for pid in claim.products:
            _accumulate(totals, claim.city_id, pid, claim.products[pid])
    for id in result:
        for cid in result[id]:
            for pid in result[id][cid]:
                var total: float = result[id][cid][pid]
                var available := purpose.available(cid, pid, "industry:" + str(id))
                result[id][cid][pid] = available / total if available < total else 1.0
    return result


func nominal_recipe_rows() -> Dictionary:
    return _model.get("recipes", {}).duplicate(true)


func purpose_inputs() -> Dictionary:
    var inputs := {}
    for rule in _model.maintenance.values():
        inputs.get_or_add(rule.placement, {})[rule.product_id] = true
    for id in _model.base:
        for pid in _model.base[id].supplements:
            inputs.get_or_add(id, {})[pid] = true
    for recipe in _model.recipes.values():
        for pid in recipe.inputs:
            inputs.get_or_add(recipe.placement, {})[pid] = true
    return inputs


# Use nominal equipment until today's maintenance fixes the coefficient.
func purpose_claims(day: int, equipment: Dictionary = {}) -> Array:
    var claims := []
    for id in _model.maintenance:
        var rule: Dictionary = _model.maintenance[id]
        var state: Dictionary = _state.maintenance[id]
        var due := 0.0
        if state.next_due_day == day:
            due = state.cycle_required
        elif state.cycle_started:
            due = state.cycle_required - state.cycle_fulfilled
        claims.append(PurposeStock.claim(0, rule.city_id, rule.product_id, "industry:" + str(rule.placement), due))
    for id in _model.base:
        var base: Dictionary = _model.base[id]
        for pid in base.supplements:
            claims.append(PurposeStock.claim(1, base.city_id, pid, "industry:" + str(id),
                base.supplements[pid] * equipment.get(id, 1.0)))
    for recipe in _model.recipes.values():
        var desired: float = recipe.nominal * equipment.get(recipe.placement, 1.0)
        for pid in recipe.inputs:
            claims.append(PurposeStock.claim(2, recipe.city_id, pid, "industry:" + str(recipe.placement),
                desired * recipe.inputs[pid]))
    return claims


func purpose_base_floor(day: int) -> Dictionary:
    var equipment := {}
    for id in _model.maintenance:
        var rule: Dictionary = _model.maintenance[id]
        var state: Dictionary = _state.maintenance[id]
        var fulfilled := 1.0
        if state.next_due_day == day:
            fulfilled = 0.0
        elif state.cycle_started:
            fulfilled = state.cycle_fulfilled / state.cycle_required
        var lower: float = POLICY.minimum_equipment + (1.0 - POLICY.minimum_equipment) * fulfilled
        equipment[rule.placement] = minf(equipment.get(rule.placement, 1.0), lower)
    var supply := {}
    for id in _model.base:
        var base: Dictionary = _model.base[id]
        for pid in base.outputs:
            _accumulate(supply, base.city_id, pid, base.outputs[pid] * equipment.get(id, 1.0) * base.self_supply)
    return supply


static func _allocation_ratios(claims: Dictionary, ledger: Ledger) -> Dictionary:
    var totals := {}
    for claim in claims.values():
        for pid in claim.products:
            _accumulate(totals, claim.city_id, pid, claim.products[pid])
    for city_id in totals:
        for pid in totals[city_id]:
            var total: float = totals[city_id][pid]
            if not _quantity(total):
                ledger.error = "invalid total claim: %s:%s" % [city_id, pid]
                return {}
            var available: float = ledger.stock.get(city_id, {}).get(pid, 0.0)
            totals[city_id][pid] = available / total if available < total else 1.0
    return totals


static func _allocate(desired: Dictionary, ratios: Dictionary, city_id: String) -> Dictionary:
    var products := {}
    var factor := 1.0
    for pid in desired:
        var fraction := _ratio(ratios, city_id, pid)
        products[pid] = desired[pid] * fraction
        if desired[pid] > 0.0:
            factor = minf(factor, fraction)
    return {"factor": factor, "products": products}


static func _ratio(ratios: Dictionary, city_id: String, pid: String) -> float:
    return ratios.get(city_id, {}).get(pid, 1.0)


static func _compile(master: Master) -> Dictionary:
    if master == null or not master.has_catalog():
        return _error("load an economy master before configuring production")
    var catalog := master.snapshot()
    var metadata: Dictionary = catalog.get("metadata", {})
    if metadata.get("profile_id") != Master.PROFILE_ID or metadata.get("schema_version") != Master.SCHEMA_VERSION:
        return _error("unsupported economy master profile or schema")
    var model := {
        "profile_id": metadata.profile_id, "profile_schema": metadata.schema_version,
        "fingerprint": JSON.stringify(catalog, "", true, true).sha256_text(),
        "cities": catalog.cities, "products": {},
        "placements": {}, "base": {}, "recipes": {}, "maintenance": {}, "nominal": {}
    }
    for pid in catalog.products:
        if pid != Master.HORSE and catalog.products[pid].initial_flow != "F":
            model.products[pid] = true

    var groups := {}
    for table in ["base_outputs", "grain_outputs", "recipe_inputs", "recipe_shares", "industry_requirements"]:
        var group := {}
        for key in _ordered_keys(catalog[table]):
            var row: Dictionary = catalog[table][key]
            var parent: String = row.type_id
            if table in ["grain_outputs", "recipe_shares"]:
                parent = row.city_id + ":" + parent
            elif table == "recipe_inputs":
                parent += ":" + str(row.recipe_no)
            if not group.has(parent):
                group[parent] = []
            group[parent].append(row)
        groups[table] = group

    var totals := {"base_output": {}, "processing_output": {}, "processing_input": {},
        "supplement_daily": {}, "maintenance_daily": {}}
    for kind in ["base", "processing"]:
        var table: Dictionary = catalog[kind + "_placements"]
        for id in _ordered_keys(table):
            var placement: Dictionary = table[id]
            var multiplier: float = placement.scale * placement.suitability * placement.technology
            if not _quantity(multiplier) or multiplier == 0.0:
                return _error("invalid placement multiplier: " + id)
            var city: String = placement.city_id
            var type_id: String = placement.type_id
            model.placements[id] = true
            var supplements := {}
            for rule in groups.industry_requirements.get(type_id, []):
                var quantity: float = rule.qty_per_B * placement.scale
                var daily: float = quantity / float(rule.period_days)
                if not _quantity(quantity) or quantity == 0.0 or daily == 0.0:
                    return _error("invalid scaled requirement: " + id + ":" + rule.product_id)
                if rule.kind == "supplement":
                    if kind == "processing":
                        return _error("processing supplements are unsupported: " + id)
                    supplements[rule.product_id] = daily
                    _accumulate(totals.supplement_daily, city, rule.product_id, daily)
                else:
                    model.maintenance[id + ":" + rule.product_id + ":maintenance"] = {
                        "city_id": city, "product_id": rule.product_id, "placement": id,
                        "quantity": quantity, "daily": daily, "period": rule.period_days
                    }
                    _accumulate(totals.maintenance_daily, city, rule.product_id, daily)
            if kind == "base":
                var outputs := {}
                var rows: Array = groups.base_outputs.get(type_id, [])
                if type_id == Master.GRAIN_TYPE:
                    rows = groups.grain_outputs[id]
                for output in rows:
                    var quantity: float = output.qty_per_B * multiplier
                    outputs[output.product_id] = quantity
                    _accumulate(totals.base_output, city, output.product_id, quantity)
                var category: String = catalog.base_types[type_id].category
                model.base[id] = {
                    "city_id": city, "outputs": outputs, "supplements": supplements,
                    "self_supply": 1.0 if supplements.is_empty() else POLICY.self_supply[category]
                }
            else:
                for share in groups.recipe_shares[id]:
                    var recipe_key: String = type_id + ":" + str(share.recipe_no)
                    var recipe: Dictionary = catalog.recipes[recipe_key]
                    var nominal: float = recipe.base_output * multiplier * (share.share_pct / 100.0)
                    var inputs := {}
                    for input in groups.recipe_inputs[recipe_key]:
                        inputs[input.product_id] = input.qty_per_output
                        _accumulate(totals.processing_input, city, input.product_id, nominal * input.qty_per_output)
                    _accumulate(totals.processing_output, city, recipe.output_pid, nominal)
                    model.recipes[city + ":" + recipe_key] = {
                        "city_id": city, "placement": id, "product_id": recipe.output_pid,
                        "nominal": nominal, "share_pct": share.share_pct, "inputs": inputs
                    }

    # Number only placements with actual maintenance requirements, in stable order.
    model["land_fresh"] = {}
    for pid in catalog.products:
        if catalog.products[pid].decay_review == "H":
            model.land_fresh[pid] = true
    var maintenance_placements := {}
    for rule in model.maintenance.values():
        maintenance_placements[rule.placement] = true
    var indices := {}
    for id in _ordered_keys(maintenance_placements):
        indices[id] = indices.size()
    model["maintenance_indices"] = indices

    for field in totals:
        for city in totals[field]:
            for pid in totals[field][city]:
                var quantity: float = totals[field][city][pid]
                if not _quantity(quantity):
                    return _error("invalid nominal %s: %s:%s" % [field, city, pid])
                _nominal_row(model.nominal, city, pid)[field] = quantity
    return model


static func _first_due(model: Dictionary, rule: Dictionary, start_day: int, schedule: String) -> int:
    var period := int(rule.period)
    if schedule == "phased_v1":
        return start_day + int(model.maintenance_indices[rule.placement]) % period
    return start_day + period - 1


static func _nominal_row(nominal: Dictionary, city: String, pid: String) -> Dictionary:
    if not nominal.has(city):
        nominal[city] = {}
    if not nominal[city].has(pid):
        nominal[city][pid] = {
            "base_output": 0.0, "processing_output": 0.0, "processing_input": 0.0,
            "supplement_daily": 0.0, "maintenance_daily": 0.0
        }
    return nominal[city][pid]


static func _normalize_stock(source: Variant, model: Dictionary) -> Dictionary:
    if not source is Dictionary:
        return _error("expected a city dictionary for stock")
    for city in source:
        if not city is String or not model.cities.has(city) or not source[city] is Dictionary:
            return _error("invalid stock city or row: " + str(city))
        for pid in source[city]:
            if not pid is String or not model.products.has(pid) or not _quantity(source[city][pid]):
                return _error("invalid stock product or quantity: %s:%s" % [city, pid])
    var normalized := {}
    for city in _ordered_keys(source):
        for pid in _ordered_keys(source[city]):
            _accumulate(normalized, city, pid, float(source[city][pid]))
    return {"ok": true, "value": normalized}


static func _same_keys(row: Dictionary, keys: Array) -> bool:
    if row.size() != keys.size():
        return false
    for key in keys:
        if not row.has(key):
            return false
    return true


static func _integer(value: Variant, minimum: int, maximum: int) -> bool:
    if value is int:
        return value >= minimum and value <= maximum
    return value is float and is_finite(value) and value == floorf(value) and value >= minimum and value <= maximum


static func _quantity(value: Variant) -> bool:
    return (value is int or value is float) and is_finite(float(value)) and value >= 0


static func _error(reason: String) -> Dictionary:
    return {"ok": false, "error": reason}


static func _ordered_keys(rows: Dictionary) -> Array:
    var keys := rows.keys()
    keys.sort()
    return keys


static func _accumulate(totals: Dictionary, city: String, pid: String, amount: float) -> void:
    if amount == 0.0:
        return
    if not totals.has(city):
        totals[city] = {}
    totals[city][pid] = totals[city].get(pid, 0.0) + amount


# A transaction's scratch stock and receipts. This object never updates live state.
class Ledger:
    var flows: Dictionary = {}
    var stock: Dictionary = {}
    var world: Dictionary = {}
    var error := ""


    func _init(opening: Dictionary) -> void:
        for city in opening:
            for pid in opening[city]:
                var row := _row(flows, city, pid)
                row.opening = opening[city][pid]
                row.closing = row.opening
        stock = opening.duplicate(true)


    func apply(field: String, amounts: Dictionary) -> bool:
        for city in amounts:
            if not stock.has(city):
                stock[city] = {}
            for pid in amounts[city]:
                var amount: float = amounts[city][pid]
                var row := _row(flows, city, pid)
                var closing: float = row.closing + FLOW_SIGNS[field] * amount
                if not is_finite(amount) or amount < 0.0 or not is_finite(closing) or closing < -ROUNDING_EPSILON:
                    error = "invalid %s flow: %s:%s" % [field, city, pid]
                    return false
                row[field] = amount
                if closing < 0.0:
                    row.correction -= closing
                    closing = 0.0
                row.closing = closing
                if closing == 0.0:
                    stock[city].erase(pid)
                else:
                    stock[city][pid] = closing
            if stock[city].is_empty():
                stock.erase(city)
        return true


    func reconcile() -> bool:
        for city in flows:
            for pid in flows[city]:
                var row: Dictionary = flows[city][pid]
                if not _balanced(row):
                    error = "city stock does not balance: %s:%s" % [city, pid]
                    return false
                if not world.has(pid):
                    world[pid] = _blank()
                for field in row:
                    world[pid][field] += row[field]
        for pid in world:
            if not _balanced(world[pid]):
                error = "world stock does not balance: " + pid
                return false
        return true


    static func _balanced(row: Dictionary) -> bool:
        var expected: float = row.opening
        for field in FLOW_SIGNS:
            expected += row[field] * FLOW_SIGNS[field]
        expected += row.correction
        return is_finite(expected) and is_finite(row.closing) and absf(expected - row.closing) <= BALANCE_EPSILON


    static func _row(all: Dictionary, city: String, pid: String) -> Dictionary:
        if not all.has(city):
            all[city] = {}
        if not all[city].has(pid):
            all[city][pid] = _blank()
        return all[city][pid]


    static func _blank() -> Dictionary:
        return {
            "opening": 0.0, "incoming": 0.0, "base_output": 0.0, "processing_output": 0.0,
            "supplement_used": 0.0, "maintenance_used": 0.0, "processing_input": 0.0,
            "closing": 0.0, "correction": 0.0
        }


func land_maintenance(day: int) -> Dictionary:
    var result := {}
    for id in _model.maintenance:
        var rule: Dictionary = _model.maintenance[id]
        var state: Dictionary = _state.maintenance[id]
        var horizon := 2 if _model.get("land_fresh", {}).has(rule.product_id) else 5
        var quantity := 0.0
        if state.cycle_started and state.next_due_day > day + 1:
            quantity += maxf(0.0, state.cycle_required - state.cycle_fulfilled)
        for date in range(int(state.next_due_day), day + horizon + 1, int(rule.period)):
            if date > day:
                quantity += rule.quantity
        _accumulate(result, rule.city_id, rule.product_id, quantity)
    return result


# Sparse requirements by offset from the committed core day.
func land_dated_maintenance(day: int, horizon: int) -> Dictionary:
    var result := {}
    for id in _model.maintenance:
        var rule: Dictionary = _model.maintenance[id]
        var state: Dictionary = _state.maintenance[id]
        var offsets: Dictionary = result.get_or_add(rule.city_id, {}).get_or_add(rule.product_id, {})
        if state.cycle_started and state.next_due_day > day + 1:
            var remaining := maxf(0.0, state.cycle_required - state.cycle_fulfilled)
            offsets["1"] = offsets.get("1", 0.0) + remaining
        for date in range(int(state.next_due_day), day + horizon + 1, int(rule.period)):
            var offset := str(date - day)
            offsets[offset] = offsets.get(offset, 0.0) + rule.quantity
    return result
