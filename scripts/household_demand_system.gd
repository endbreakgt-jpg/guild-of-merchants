extends RefCounted
class_name HouseholdDemandSystem

const Master = preload("res://scripts/economy_master.gd")
const Catalog = preload("res://scripts/household_catalog.gd")
const STATE_SCHEMA := 1
const MAX_DAY := 9007199254740991
const EPSILON := 0.000001
const ROUNDING_EPSILON := 0.000000001
const PROGRESS_EPSILON := 0.000000000001
const PRICE_SELECTION_ELASTICITY := 0.7
const RELATIVE_PRICE_RANGE := Vector2(0.25, 4.0)
const SELECTION_RANGE := Vector2(0.5, 2.0)
const TOTAL_RANGE := Vector2(0.25, 1.25)
const PHASES := ["current_normal_used", "current_substitute_used", "deferred_normal_used", "deferred_substitute_used"]

var _catalog: Dictionary = {}
var _baseline: Dictionary = {}
var _state: Dictionary = {}
var ale_factor := 1


func configure(master: Master, household_dir: String, start_day: Variant) -> Dictionary:
    if not _integer(start_day, 0, MAX_DAY - 1):
        return _failure("invalid start day")
    var prepared := _prepare(master, household_dir)
    if not prepared.ok:
        return prepared
    _catalog = prepared.catalog
    _baseline = prepared.baseline
    _state = _new_state(_catalog, int(start_day))
    return {"ok": true}


func get_nominal_projection() -> Dictionary:
    return _baseline.get("quantities", {}).duplicate(true)


func get_price_projection(prices: Dictionary = {}) -> Dictionary:
    if _state.is_empty():
        return _failure("household demand is not configured")
    var normalized := _validate_input(prices, true)
    if not normalized.ok:
        return normalized
    var result := _baseline.duplicate(true) if normalized.value.is_empty() else _projection(_catalog, normalized.value)
    if ale_factor == 1 or not result.ok:
        return result
    # Only adjust the fresh projection. Keep baseline shares, price index and u0 intact.
    var tiers: Dictionary = result.classes["RE0003:DG10"]
    var products: Dictionary = _catalog.groups.DG10.products
    if ale_factor != 3 or tiers.size() != Catalog.CLASSES.size():
        return _failure("invalid ale projection")
    var extra := 0.0
    for tier in Catalog.CLASSES:
        if not tiers.has(tier):
            return _failure("invalid ale tier")
        var row: Dictionary = tiers[tier]
        var delta: float = (ale_factor - 1) * row.quantities.PR007
        var total: float = row.u + delta * products.PR007.fulfillment_per_unit
        if not _quantity(total):
            return _failure("invalid ale total")
        row["ordinary_u"] = row.u
        row["extra_ale"] = delta
        row.u = total
        row.quantities.PR007 += delta
        extra += delta
        for pid in products:
            var units: float = row.quantities[pid] * products[pid].fulfillment_per_unit
            row.shares[pid] = units / total if total > 0.0 else 0.0
    _add(result.quantities, "RE0003", "PR007", extra)
    return result


func get_substitution_info(group_id: String, city_id: String = "", tier: String = "") -> Dictionary:
    var group: Dictionary = _catalog.get("groups", {}).get(group_id, {})
    if group.is_empty() or (tier != "" and not tier in Catalog.CLASSES):
        return {}
    var plan: Dictionary = _catalog.plans.get(city_id + ":" + group_id, {})
    if not city_id.is_empty() and plan.is_empty():
        return {}
    var info := group.duplicate(true)
    info["quality_rule"] = "target_tier_at_most_source_tier"
    if not plan.is_empty():
        info["regional_shares"] = plan.regional_shares.duplicate()
        info["tiers"] = plan.tiers.duplicate(true)
    var eligible := {}
    for pid in group.products:
        var item: Dictionary = group.products[pid]
        var share: float = plan.get("regional_shares", {}).get(pid, item.mid_share_pct)
        eligible[pid] = share > 0.0 and item.initial_flow != "F" and (tier == "" or item[tier + "_preference"] > 0.0)
    var targets := {}
    for source in group.products:
        var candidates := []
        if eligible[source] and group.policy.substitute_cap > 0.0:
            for target in group.products:
                if target != source and eligible[target] and group.products[target].quality_tier <= group.products[source].quality_tier:
                    candidates.append(target)
        targets[source] = candidates
    info["eligible_targets"] = targets
    return info


func snapshot() -> Dictionary:
    return _state.duplicate(true)


func restore(master: Master, household_dir: String, state: Dictionary) -> Dictionary:
    var prepared := _prepare(master, household_dir)
    if not prepared.ok:
        return prepared
    var expected := _new_state(prepared.catalog, 0)
    if state.size() != expected.size():
        return _failure("invalid household state fields")
    for field in expected:
        if not state.has(field):
            return _failure("missing household state field: " + field)
        if expected[field] is String and (not state[field] is String or state[field] != expected[field]):
            return _failure("incompatible household state: " + field)
    if not _integer(state.schema_version, STATE_SCHEMA, STATE_SCHEMA) or not _integer(
        state.household_schema, Catalog.SCHEMA, Catalog.SCHEMA
    ) or not _integer(state.revision, Catalog.REVISION, Catalog.REVISION):
        return _failure("invalid household revision types")
    if not _integer(state.start_day, 0, MAX_DAY - 1) or not _integer(state.last_day, int(state.start_day) - 1, MAX_DAY - 1):
        return _failure("invalid household state days")
    if not state.deferred is Dictionary:
        return _failure("invalid household deferred ledger")
    for key in state.deferred:
        if not key is String:
            return _failure("deferred keys must be strings")
    var restored := {}
    for key in Catalog.sorted_keys(state.deferred):
        var parts: PackedStringArray = str(key).split(":")
        if parts.size() != 3 or not parts[2] in Catalog.CLASSES:
            return _failure("invalid deferred key: " + str(key))
        var address := parts[0] + ":" + parts[1]
        var plan: Dictionary = prepared.catalog.plans.get(address, {})
        var qty: Variant = state.deferred[key]
        if plan.is_empty() or not _quantity(qty):
            return _failure("unknown deferred key or invalid quantity: " + key)
        var cap: float = plan.tiers[parts[2]].cap
        if qty > cap + ROUNDING_EPSILON or (qty > 0.0 and (cap == 0.0 or state.last_day < state.start_day)):
            return _failure("deferred quantity outside allowed range: " + key)
        if qty > 0.0:
            restored[key] = minf(qty, cap)
    expected.start_day = int(state.start_day)
    expected.last_day = int(state.last_day)
    expected.deferred = restored
    _catalog = prepared.catalog
    _baseline = prepared.baseline
    _state = expected
    return {"ok": true}


# The coordinator can commit by replacing this engine with the returned candidate.
func with_ale_factor(factor: int):
    var view = get_script().new()
    view._catalog = _catalog
    view._baseline = _baseline
    view._state = _state.duplicate()
    view.ale_factor = factor
    return view


func prepare_market_day(day: Variant, available_stock: Dictionary, prices: Dictionary = {}) -> Dictionary:
    var candidate = with_ale_factor(ale_factor)
    var report: Dictionary = candidate.step_day(day, available_stock, prices)
    if not report.ok:
        return report
    return {"ok": true, "candidate": candidate, "report": report}


func step_day(day: Variant, available_stock: Dictionary, prices: Dictionary = {}) -> Dictionary:
    if _state.is_empty():
        return _failure("household demand is not configured")
    if not _integer(day, _state.last_day + 1, _state.last_day + 1) or int(day) >= MAX_DAY:
        return _failure("expected the next household day")
    var input := _validate_input(available_stock, false)
    if not input.ok:
        return input
    var adjusted := _baseline
    if ale_factor != 1 or not prices.is_empty():
        adjusted = get_price_projection(prices)
        if not adjusted.ok:
            return adjusted
    var ledger := Ledger.new(input.value)
    var classes := {}
    var substitute: Array[Dictionary] = []
    var repayment_quantities := {}
    var next_deferred := {}
    for address in _catalog.plans:
        var plan: Dictionary = _catalog.plans[address]
        var group: Dictionary = _catalog.groups[plan.group_id]
        var plans: Dictionary = adjusted.classes[address]
        var current := {}
        for tier in Catalog.CLASSES:
            current[tier] = plans[tier].u
        var outcome := _consume(address, plan.city_id, group, plans, current, ledger, "current", substitute)
        if not ledger.error.is_empty():
            return _failure(ledger.error)
        classes[address] = {}
        for tier in Catalog.CLASSES:
            classes[address][tier] = {"current": outcome[tier]}

    for address in _catalog.plans:
        var plan: Dictionary = _catalog.plans[address]
        var group: Dictionary = _catalog.groups[plan.group_id]
        var policy: Dictionary = group.policy
        var plans: Dictionary = adjusted.classes[address]
        var repay := {}
        var pending := {}
        for tier in Catalog.CLASSES:
            var key: String = address + ":" + tier
            var cap: float = plan.tiers[tier].cap
            var old: float = _state.deferred.get(key, 0.0)
            var decay: float = old * policy.decay_daily
            var post_decay := old - decay
            var eligible := minf(cap, post_decay)
            var requested := minf(eligible, plans[tier].u * policy.repay_daily_ratio)
            repay[tier] = requested
            pending[tier] = {"old": old, "decay": decay, "discard_open": post_decay - eligible,
                "eligible": eligible, "requested": requested, "cap": cap}
            for pid in group.products:
                var qty: float = requested * plans[tier].shares[pid] / group.products[pid].fulfillment_per_unit
                _add(repayment_quantities, plan.city_id, pid, qty)
        var outcome := _consume(address, plan.city_id, group, plans, repay, ledger, "deferred", substitute)
        if not ledger.error.is_empty():
            return _failure(ledger.error)
        for tier in Catalog.CLASSES:
            var row: Dictionary = classes[address][tier]
            var deferred: Dictionary = pending[tier]
            deferred["consumption"] = outcome[tier]
            deferred["repaid"] = outcome[tier].normal + outcome[tier].substituted
            deferred["accrued"] = policy.retain * row.current.unmet
            var balance: float = maxf(0.0, deferred.eligible - deferred.repaid) + deferred.accrued
            deferred["closing"] = minf(deferred.cap, balance)
            deferred["discard_close"] = balance - deferred.closing
            deferred["lost_current"] = row.current.unmet - deferred.accrued
            var expected: float = deferred.old - deferred.decay - deferred.discard_open - deferred.repaid + deferred.accrued - deferred.discard_close
            if (not _quantity(balance) or not _quantity(deferred.closing) or not is_finite(expected)
                or deferred.repaid > deferred.requested + EPSILON or absf(expected - deferred.closing) > EPSILON):
                return _failure("invalid deferred balance: " + address + ":" + tier)
            if deferred.closing > 0.0:
                next_deferred[address + ":" + tier] = deferred.closing
            row["price"] = plans[tier].duplicate(true)
            row["deferred"] = deferred
    if not ledger.reconcile():
        return _failure(ledger.error)
    _state.last_day = int(day)
    _state.deferred = next_deferred
    return {"ok": true, "day": int(day), "flows": ledger.flows, "world": ledger.world, "closing_stock": ledger.stock,
        "classes": classes, "substitutions": substitute, "nominal_quantities": _baseline.quantities.duplicate(true),
        "desired_quantities": adjusted.quantities.duplicate(true), "repayment_quantities": repayment_quantities}


static func _new_state(catalog: Dictionary, start_day: int) -> Dictionary:
    return {"schema_version": STATE_SCHEMA, "profile_id": Master.PROFILE_ID, "household_schema": Catalog.SCHEMA,
        "policy_id": Catalog.POLICY_ID, "revision": Catalog.REVISION, "catalog_fingerprint": catalog.fingerprint,
        "start_day": start_day, "last_day": start_day - 1, "deferred": {}}


static func _prepare(master: Master, path: String) -> Dictionary:
    var reader := Catalog.new()
    var frozen := reader.load_for(master, path)
    if frozen.is_empty():
        return {"ok": false, "error": "invalid household catalog", "errors": reader.errors.duplicate(true)}
    var baseline := _projection(frozen, {})
    if not baseline.ok:
        return baseline
    return {"ok": true, "catalog": frozen, "baseline": baseline}


static func _projection(catalog: Dictionary, prices: Dictionary) -> Dictionary:
    var classes := {}
    var quantities := {}
    for address in catalog.plans:
        var plan: Dictionary = catalog.plans[address]
        var group: Dictionary = catalog.groups[plan.group_id]
        var city_prices: Dictionary = prices.get(plan.city_id, {})
        var ratios := {}
        for pid in group.products:
            var base_price: float = group.products[pid].base_price
            var ratio: float = city_prices.get(pid, base_price) / base_price
            if not is_finite(ratio):
                return _failure("nonfinite relative price: " + address + ":" + pid)
            ratios[pid] = clampf(ratio, RELATIVE_PRICE_RANGE.x, RELATIVE_PRICE_RANGE.y)
        var result := {}
        for tier in Catalog.CLASSES:
            var baseline: Dictionary = plan.tiers[tier]
            var shares := {}
            var quality_share := [0.0, 0.0]
            var quality_weight := [0.0, 0.0]
            var index := 0.0
            var baseline_prices := true
            for pid in group.products:
                var quality: int = group.products[pid].quality_tier
                var share: float = baseline.shares[pid]
                var ratio: float = ratios[pid]
                index += share * ratio
                baseline_prices = baseline_prices and (share == 0.0 or ratio == 1.0)
                quality_share[quality] += share
                var weight := share * clampf(pow(ratio, -PRICE_SELECTION_ELASTICITY), SELECTION_RANGE.x, SELECTION_RANGE.y)
                quality_weight[quality] += weight
                shares[pid] = weight
            if index == 0.0 or baseline_prices:
                index = 1.0
            var raw_multiplier := pow(index, -float(group.policy.total_elasticity))
            if not is_finite(raw_multiplier):
                return _failure("nonfinite price response: " + address + ":" + tier)
            var u0: float = baseline.u0
            var desired := u0 * clampf(raw_multiplier, TOTAL_RANGE.x, TOTAL_RANGE.y)
            var wanted := {}
            var baseline_qty := {}
            for pid in group.products:
                var quality: int = group.products[pid].quality_tier
                if baseline_prices:
                    shares[pid] = baseline.shares[pid]
                elif quality_weight[quality] > 0.0:
                    shares[pid] = shares[pid] / quality_weight[quality] * quality_share[quality]
                var k: float = group.products[pid].fulfillment_per_unit
                var qty: float = desired * shares[pid] / k
                var qty0: float = u0 * baseline.shares[pid] / k
                if not _quantity(qty) or not _quantity(qty0):
                    return _failure("nonfinite household quantity: " + address + ":" + pid)
                wanted[pid] = qty
                baseline_qty[pid] = qty0
                _add(quantities, plan.city_id, pid, qty)
                if not _quantity(quantities.get(plan.city_id, {}).get(pid, 0.0)):
                    return _failure("nonfinite household quantity total: " + address + ":" + pid)
            if not _quantity(desired):
                return _failure("nonfinite desired fulfillment: " + address + ":" + tier)
            result[tier] = {"u0": u0, "u": desired, "index": index, "shares": shares,
                "baseline_shares": baseline.shares.duplicate(), "quantities": wanted, "baseline_quantities": baseline_qty,
                "suppressed": maxf(0.0, u0 - desired), "increased": maxf(0.0, desired - u0)}
        classes[address] = result
    return {"ok": true, "classes": classes, "quantities": quantities}


func _consume(address: String, city: String, group: Dictionary, plans: Dictionary, budgets: Dictionary,
    ledger: Ledger, phase: String, substitutions: Array[Dictionary]) -> Dictionary:
    var result := {}
    var lots: Array[Dictionary] = []
    for tier in Catalog.CLASSES:
        result[tier] = {"wanted": budgets[tier], "normal": 0.0, "substituted": 0.0, "unmet": 0.0, "products": {}}
    for pid in group.products:
        var k: float = group.products[pid].fulfillment_per_unit
        var quantities := {}
        var total := 0.0
        for tier in Catalog.CLASSES:
            var wanted: float = budgets[tier] * plans[tier].shares[pid] / k
            quantities[tier] = wanted
            total += wanted
        if not _quantity(total):
            ledger.error = "nonfinite normal demand: " + address + ":" + pid
            return {}
        var stock := ledger.available(city, pid)
        var fraction := stock / total if stock < total else 1.0
        var consumed := 0.0
        for tier in Catalog.CLASSES:
            var amount: float = quantities[tier] * fraction
            var achieved := amount * k
            var wanted: float = budgets[tier] * plans[tier].shares[pid]
            var missing := maxf(0.0, wanted - achieved)
            consumed += amount
            result[tier].normal += achieved
            result[tier].products[pid] = {"wanted": wanted, "normal_quantity": amount, "unmet_before_substitution": missing}
            var limit: float = missing * group.policy.substitute_cap
            if limit > PROGRESS_EPSILON:
                lots.append({"tier": tier, "source": pid, "remaining": limit, "budget": limit, "targets": {}})
        if not ledger.debit(city, pid, phase + "_normal_used", consumed):
            return {}

    if not lots.is_empty() and not _substitute(city, group.products, plans, lots, ledger, phase):
        return {}
    for lot in lots:
        var awarded := 0.0
        var source_quality: int = group.products[lot.source].quality_tier
        for pid in lot.targets:
            var delivered: float = lot.targets[pid]
            if delivered <= 0.0 or not is_finite(delivered) or pid == lot.source or group.products[pid].quality_tier > source_quality:
                ledger.error = "invalid substitution target: " + address + ":" + pid
                return {}
            awarded += delivered
            substitutions.append({"city_id": city, "group_id": group.group_id, "class": lot.tier,
                "phase": phase, "source": lot.source, "target": pid, "fulfillment": delivered,
                "quantity": delivered / group.products[pid].fulfillment_per_unit})
        if not _quantity(awarded) or awarded > lot.budget + EPSILON:
            ledger.error = "substitution exceeded lot budget: " + address + ":" + lot.source
            return {}
        result[lot.tier].substituted += awarded
    for tier in Catalog.CLASSES:
        var row: Dictionary = result[tier]
        var remaining: float = row.wanted - row.normal - row.substituted
        if not is_finite(remaining) or remaining < -ROUNDING_EPSILON:
            ledger.error = "invalid household fulfillment: " + address + ":" + tier
            return {}
        row.unmet = maxf(0.0, remaining)
    return result


func _substitute(city: String, products: Dictionary, plans: Dictionary, lots: Array[Dictionary],
    ledger: Ledger, phase: String) -> bool:
    # A capped target has spent its allocation for this phase, even when
    # floating-point division leaves a positive residue in the physical ledger.
    var exhausted := {}
    for round_number in range(products.size() + 1):
        var proposed := []
        var totals := {}
        for lot in lots:
            var proposals := {}
            proposed.append(proposals)
            if lot.remaining <= PROGRESS_EPSILON:
                continue
            var weights: Dictionary = plans[lot.tier].shares
            var quality: int = products[lot.source].quality_tier
            var sum := 0.0
            for pid in products:
                if (not exhausted.has(pid) and pid != lot.source and weights[pid] > 0.0 and products[pid].initial_flow != "F"
                    and products[pid].quality_tier <= quality and ledger.available(city, pid) > 0.0):
                    sum += weights[pid]
                    proposals[pid] = weights[pid]
            for pid in proposals:
                var claim: float = lot.remaining * (proposals[pid] / sum)
                proposals[pid] = claim
                totals[pid] = totals.get(pid, 0.0) + claim
        if totals.is_empty():
            return true
        var fractions := {}
        var used := {}
        var limited := false
        for pid in products:
            if not totals.has(pid):
                continue
            var capacity: float = ledger.available(city, pid) * products[pid].fulfillment_per_unit
            var total: float = totals[pid]
            if not _quantity(capacity) or not _quantity(total):
                ledger.error = "nonfinite substitution capacity or proposal: " + city + ":" + pid
                return false
            if capacity <= total:
                exhausted[pid] = true
            if capacity < total:
                fractions[pid] = capacity / total
                limited = true
            else:
                fractions[pid] = 1.0
        var progress := 0.0
        for i in lots.size():
            var lot: Dictionary = lots[i]
            var fulfilled := 0.0
            for pid in proposed[i]:
                var amount: float = proposed[i][pid] * fractions[pid]
                if amount > 0.0:
                    fulfilled += amount
                    lot.targets[pid] = lot.targets.get(pid, 0.0) + amount
                    used[pid] = used.get(pid, 0.0) + amount
            lot.remaining = maxf(0.0, lot.remaining - fulfilled)
            progress += fulfilled
        for pid in products:
            if used.has(pid) and not ledger.debit(city, pid, phase + "_substitute_used", used[pid] / products[pid].fulfillment_per_unit):
                return false
        if not limited or progress <= PROGRESS_EPSILON:
            return true
        if round_number == products.size():
            ledger.error = "substitution exceeded redistribution bound: " + city
            return false
    return true


func _validate_input(source: Dictionary, is_prices: bool) -> Dictionary:
    for city in source:
        if not city is String or not _catalog.cities.has(city) or not source[city] is Dictionary:
            return _failure("invalid city input: " + str(city))
        for pid in source[city]:
            var value: Variant = source[city][pid]
            if not pid is String or not _catalog.prices.has(pid) or not _quantity(value) or (is_prices and value == 0.0):
                return _failure("invalid product input or quantity: %s:%s" % [city, pid])
    var result := {}
    for city in Catalog.sorted_keys(source):
        for pid in Catalog.sorted_keys(source[city]):
            _add(result, city, pid, float(source[city][pid]))
    return {"ok": true, "value": result}


static func _add(matrix: Dictionary, city: String, pid: String, quantity: float) -> void:
    if quantity == 0.0:
        return
    if not matrix.has(city):
        matrix[city] = {}
    matrix[city][pid] = matrix[city].get(pid, 0.0) + quantity


static func _quantity(value: Variant) -> bool:
    return (value is int or value is float) and is_finite(float(value)) and value >= 0.0


static func _integer(value: Variant, minimum: int, maximum: int) -> bool:
    if value is int:
        return value >= minimum and value <= maximum
    return value is float and is_finite(value) and value == floorf(value) and value >= minimum and value <= maximum


static func _failure(reason: String) -> Dictionary:
    return {"ok": false, "error": reason}


class Ledger:
    var flows: Dictionary = {}
    var stock: Dictionary
    var world: Dictionary = {}
    var error := ""


    func _init(opening: Dictionary) -> void:
        stock = opening.duplicate(true)
        for cid in opening:
            flows[cid] = {}
            for pid in opening[cid]:
                var row := _blank()
                row.opening = opening[cid][pid]
                row.closing = row.opening
                flows[cid][pid] = row


    func available(city: String, pid: String) -> float:
        return stock.get(city, {}).get(pid, 0.0)


    func debit(city: String, pid: String, phase: String, quantity: float) -> bool:
        if quantity == 0.0:
            return true
        var left := available(city, pid) - quantity
        if not is_finite(quantity) or not is_finite(left) or quantity < 0.0 or left < -ROUNDING_EPSILON:
            error = "invalid stock withdrawal: %s:%s:%s" % [city, pid, phase]
            return false
        var row: Dictionary = flows[city][pid]
        row[phase] += quantity
        row.correction += maxf(0.0, -left)
        row.closing = maxf(0.0, left)
        if left <= 0.0:
            stock[city].erase(pid)
            if stock[city].is_empty():
                stock.erase(city)
        else:
            stock[city][pid] = left
        return true


    func reconcile() -> bool:
        for city in flows:
            for pid in flows[city]:
                var row: Dictionary = flows[city][pid]
                if not _balanced(row):
                    error = "city consumption does not balance: %s:%s" % [city, pid]
                    return false
                if not world.has(pid):
                    world[pid] = _blank()
                for field in row:
                    world[pid][field] += row[field]
        for pid in world:
            if not _balanced(world[pid]):
                error = "world consumption does not balance: " + pid
                return false
        return true


    static func _balanced(row: Dictionary) -> bool:
        var expected: float = row.opening
        for phase in PHASES:
            expected -= row[phase]
        expected += row.correction
        return is_finite(expected) and is_finite(row.closing) and absf(expected - row.closing) <= EPSILON


    static func _blank() -> Dictionary:
        var row := {"opening": 0.0, "closing": 0.0, "correction": 0.0}
        for phase in PHASES:
            row[phase] = 0.0
        return row


func land_repayment(projection: Dictionary) -> Dictionary:
    var result := {}
    for address in projection.classes:
        var plan: Dictionary = _catalog.plans[address]
        var group: Dictionary = _catalog.groups[plan.group_id]
        for tier in Catalog.CLASSES:
            var cost: Dictionary = projection.classes[address][tier]
            var remaining: float = _state.deferred.get(address + ":" + tier, 0.0)
            var cap: float = cost.u0 * group.policy.cap_days
            for date in range(5):
                remaining = minf(cap, remaining - remaining * group.policy.decay_daily)
                var repaid := minf(remaining, cost.u * group.policy.repay_daily_ratio)
                remaining -= repaid
                if repaid <= 0.0:
                    break
                for pid in cost.shares:
                    if date < 2 or not _catalog.items_fresh.has(pid):
                        _add(result, plan.city_id, pid, repaid * cost.shares[pid] / group.products[pid].fulfillment_per_unit)
    return result


# Project repayment without booking new arrears or consuming inventory.
func land_dated_repayment(projection: Dictionary, horizon: int) -> Dictionary:
    var result := {}
    for address in projection.classes:
        var plan: Dictionary = _catalog.plans[address]
        var group: Dictionary = _catalog.groups[plan.group_id]
        for tier in Catalog.CLASSES:
            var cost: Dictionary = projection.classes[address][tier]
            var remaining: float = _state.deferred.get(address + ":" + tier, 0.0)
            if remaining <= 0.0:
                continue
            var cap: float = cost.u0 * group.policy.cap_days
            for offset in range(1, horizon + 1):
                remaining = minf(cap, remaining - remaining * group.policy.decay_daily)
                var repaid := minf(remaining, cost.u * group.policy.repay_daily_ratio)
                if repaid <= 0.0:
                    break
                remaining -= repaid
                var date := str(offset)
                for pid in cost.shares:
                    var offsets: Dictionary = result.get_or_add(plan.city_id, {}).get_or_add(pid, {})
                    offsets[date] = offsets.get(date, 0.0) + repaid * cost.shares[pid] / group.products[pid].fulfillment_per_unit
    return result
