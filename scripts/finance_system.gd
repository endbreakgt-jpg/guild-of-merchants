extends RefCounted

static func account(type: String, id: String, subaccount: String = "") -> Array:
    return [type, id, subaccount]

static func actor(record: Dictionary, is_player: bool = false) -> Array:
    return account("player" if is_player else "npc", String(record.get("id", "YOU")))

static func public_account(city: String, pocket: String = "funds") -> Array:
    return account("city_public", city, pocket)

static func boundary(city: String, purpose: String) -> Array:
    return account("unmodeled", city, purpose)

static func escrow(npc: Dictionary, job: Dictionary) -> Array:
    return account("escrow", "%s@%d" % [npc.id, job.departure_day], job.source_city)

static func leg(source: Array, destination: Array, amount: float, reason: String) -> Array:
    if amount < 0:
        return [destination, source, -amount, reason]
    return [source, destination, amount, reason]

static func write(record: Dictionary, field: String, delta: float, optional: bool = false) -> Array:
    return [record, field, float(record.get(field, 0.0)) + delta, optional]

# Callers retain their existing eligibility checks and net arithmetic. Validate the
# complete batch before writing into the authoritative game dictionaries.
static func apply(writes: Array, legs: Array, allow_overdraft: bool = false,
        world = null, opening_escrow: Array = []) -> bool:
    for item in legs:
        if not item is Array or item.size() != 4:
            return false
        if not _valid_account(item[0]) or not _valid_account(item[1]) or not _finite_number(item[2]) or item[2] < 0.0:
            return false
        if not item[3] is String or item[3].is_empty():
            return false
    for item in writes:
        if not item is Array or item.size() != 4 or not item[0] is Dictionary or not item[1] is String:
            return false
        if item[0].is_empty() or (not item[3] and not item[0].has(item[1])) or not _finite_number(item[2]):
            return false
        if not allow_overdraft and item[2] < 0.0:
            return false
    if world != null and not accounts_exist(world, legs, opening_escrow):
        return false
    for item in writes:
        item[0][item[1]] = item[2]
    return true

static func snapshot(w) -> Dictionary:
    var balances := {}
    balances[actor(w.player, true)] = float(w.player.get("cash", 0.0))
    for id in w.cities:
        var city: Dictionary = w.cities[id]
        balances[public_account(id)] = float(city.get("funds", 0.0))
        balances[public_account(id, "treasury")] = float(city.get("treasury", 0.0))
    for npc in w.traders:
        balances[actor(npc)] = float(npc.cash)
        var job: Dictionary = npc.get("carrier_job", {})
        if npc.enroute and job.get("movement_kind") == "mixed":
            for item in job.jobs:
                balances[commercial_escrow(npc, item, "goods")] = float(item.reserved_goods)
                balances[commercial_escrow(npc, item, "reward")] = float(item.reserved_reward)
        if npc.enroute and job.get("movement_kind") == "commission":
            if job.get("settlement_model") == COMMERCIAL:
                balances[commercial_escrow(npc, job, "goods")] = float(job.reserved_goods)
                balances[commercial_escrow(npc, job, "reward")] = float(job.reserved_reward)
            else:
                balances[escrow(npc, job)] = float(job.reserved_reward)
    if w.get("_warehouse") != null:
        w._warehouse.balances(balances)
    if w.get("_player_contracts") != null:
        w._player_contracts.balances(balances)
    var positions: Dictionary = w.get("city_private") if w.get("city_private") != null else {}
    for city in positions:
        balances[private_account(city)] = positions[city]
    return balances

static func managed(ref: Array) -> bool:
    return ref[0] in ["player", "npc", "city_public", "city_private", "escrow"]

static func _finite_number(value) -> bool:
    return (value is float or value is int) and is_finite(float(value))

static func _valid_account(ref) -> bool:
    if not ref is Array or ref.size() != 3:
        return false
    if not ref[0] is String or not ref[1] is String or not ref[2] is String:
        return false
    if ref[0] == "unmodeled":
        return not ref[2].is_empty()
    if ref[0] == "external":
        return not ref[1].is_empty() and ref[2].is_empty()
    return managed(ref) and not ref[1].is_empty()

# Validate managed endpoints against live state. A reservation may open its
# escrow in the same operation that attaches the job to an existing carrier.
static func accounts_exist(w, legs: Array, opening_escrow: Array) -> bool:
    for item in legs:
        for ref in [item[0], item[1]]:
            if not _exists(w, ref, opening_escrow):
                return false
    return true

static func _exists(w, ref: Array, opening_escrow: Array) -> bool:
    match ref[0]:
        "unmodeled":
            return true
        "player":
            return ref == actor(w.player, true)
        "city_public":
            return w.cities.has(ref[1]) and ref[2] in ["funds", "treasury"]
        "npc":
            for npc in w.traders:
                if npc.id == ref[1]:
                    return true
        "escrow":
            if ref[1].begins_with("player_contract:"):
                return w.get("_player_contracts") != null and w._player_contracts.escrow_exists(ref, opening_escrow)
            if ref == opening_escrow:
                return true
            if w.get("_warehouse") != null and not w._warehouse.escrow_binding(ref,{}).is_empty():
                return true
            for npc in w.traders:
                var job: Dictionary = npc.get("carrier_job", {})
                if npc.enroute and job.get("movement_kind") == "mixed" and ref[2] in ["goods", "reward"]:
                    for item in job.jobs:
                        if commercial_escrow(npc,item,ref[2]) == ref:
                            return true
                if npc.enroute and job.get("movement_kind") == "commission" and escrow(npc, job) == ref:
                    return true
    return false

const MODES := ["legacy", "accounting", "finite"]
const ROUNDING_TOLERANCE := 0.0000000001
const COMMERCIAL := "commercial_v1"
const PRIVATE_MODEL := "position_v1"
const PRIVATE_PURPOSES := ["market", "market_purchase", "maintenance", "information",
    "fair_fee", "stall_buyer", "stall_fee", "stall_commission", "escort_travel", "escort_hire"]

static func private_account(city: String) -> Array:
    return account("city_private", city)

static func commercial_escrow(npc: Dictionary, job: Dictionary, pocket: String) -> Array:
    var id := "job:%d" % int(job.job_id) if job.has("movement_id") else "%s@%d" % [npc.id, job.departure_day]
    return account("escrow", id, pocket)

static func storage_escrow(entry: Dictionary) -> Array:
    return account("escrow","warehouse:%d" % int(entry.id),"storage")

static func commercial_jobs(movement: Dictionary) -> Array:
    if movement.get("movement_kind") == "mixed":
        return movement.get("jobs", [])
    return [movement]

static func uses_private_finance(mode: String) -> bool:
    return mode in ["accounting", "finite"]

static func available(w, ref: Array) -> float:
    if not _valid_account(ref):
        return -1.0
    var binding := _resolve(w, ref, {})
    if binding.is_empty():
        return -1.0
    var balance = binding[0].get(binding[1])
    return float(balance) if _finite_number(balance) and balance >= 0.0 else -1.0

# The ceiling is the quantity available after non-financial constraints.
static func affordable_amount(balance: float, fixed: float, unit: float, ceiling: float) -> float:
    if not is_finite(balance) or not is_finite(fixed) or not is_finite(unit) or not is_finite(ceiling):
        return 0.0
    if balance < 0.0 or fixed < 0.0 or unit < 0.0 or ceiling < 0.0 or balance + ROUNDING_TOLERANCE < fixed:
        return 0.0
    if unit == 0.0 or fixed + ceiling * unit <= balance + ROUNDING_TOLERANCE:
        return ceiling
    return minf(ceiling, maxf(0.0, (balance - fixed) / unit))

static func affordable_quantity(balance: float, fixed: float, unit: float, ceiling: int) -> int:
    var quantity := floori(affordable_amount(balance, fixed, unit, ceiling))
    if quantity < ceiling:
        if affordable_amount(balance, fixed, unit, quantity + 1) >= quantity + 1:
            quantity += 1
    return quantity

static func market_account(city: String, purpose: String, mode: String) -> Array:
    if uses_private_finance(mode) and purpose in PRIVATE_PURPOSES:
        return private_account(city)
    return boundary(city, purpose)

static func initial_position(rank: int, coefficient: float) -> float:
    return maxf(0.0, rank) * coefficient

static func valid_commercial_job(job: Dictionary) -> bool:
    if job.get("settlement_model") != COMMERCIAL or job.get("payer_type") != "city_private":
        return false
    var goods_city: Variant = job.get("destination_city")
    var reward_city: Variant = job.get("source_city") if job.get("order_origin") == "sale" else goods_city
    if job.get("payer_id") != goods_city or job.get("commissioner_id") != reward_city or job.get("commissioner_type") != "city_private":
        return false
    for field in ["quantity", "goods_unit_price", "goods_amount", "reserved_goods", "reward", "reserved_reward"]:
        if not _finite_number(job.get(field)) or job[field] < 0.0:
            return false
    if job.get("order_origin") == "sale":
        if not goods_city is String or not reward_city is String or job.goods_amount <= job.reward:
            return false
        if job.get("goods_payer") != private_account(goods_city) or job.get("reward_payer") != private_account(reward_city):
            return false
    return (job.goods_amount == job.goods_unit_price * job.quantity
        and job.goods_amount == job.reserved_goods and job.reward == job.reserved_reward)

# Resolve all live accounts, derive one net update per account, and validate the
# whole batch before changing any balance. Staged escrow comes from an unattached
# job whose fields are zero until this reservation succeeds.
static func settle(w, legs: Array, staged: Dictionary = {}, allow_private_debt: bool = true,
        allow_stall_loss: bool = false) -> bool:
    var result := _prepare_settlement(w, legs, staged, allow_private_debt, allow_stall_loss, w.finance_mode == "finite")
    if not result.ok:
        return false
    for entry in result.writes:
        entry[0][entry[1]] = entry[2]
    return true

static func quote(w, legs: Array, staged: Dictionary = {}, stall_proceeds: bool = false) -> Dictionary:
    var result := _prepare_settlement(w, legs, staged, w.finance_mode == "accounting",
        stall_proceeds, w.finance_mode == "finite")
    result.erase("writes")
    return result

static func _prepare_settlement(w, legs: Array, staged: Dictionary, allow_private_debt: bool,
        allow_stall_loss: bool, strict: bool) -> Dictionary:
    var deltas := {}
    var bindings := {}
    var debits := {}
    var sale_proceeds := 0.0
    for item in legs:
        if not item is Array or item.size() != 4 or not _valid_account(item[0]) or not _valid_account(item[1]):
            return {"ok":false, "reason":"invalid_transaction"}
        if not _finite_number(item[2]) or item[2] < 0.0 or not item[3] is String or item[3].is_empty():
            return {"ok":false, "reason":"invalid_transaction"}
        if strict and item[0] != item[1]:
            debits[item[0]] = debits.get(item[0], 0.0) + item[2]
        for side in [0, 1]:
            var ref: Array = item[side]
            if not managed(ref):
                continue
            if not bindings.has(ref):
                var binding := _resolve(w, ref, staged)
                if binding.is_empty():
                    return {"ok":false, "reason":"invalid_account"}
                bindings[ref] = binding
            deltas[ref] = deltas.get(ref, 0.0) + (item[2] if side == 1 else -item[2])
    if strict:
        # The buyer must fund the entire gross from its opening balance before
        # its genuine sale proceeds may cover the player's stall expenses.
        for item in legs:
            if item[3] == "stall_sale" and item[0][0] == "city_private" and item[1][0] == "player":
                var payer: Array = bindings[item[0]]
                if debits[item[0]] <= float(payer[0].get(payer[1], -1.0)) + ROUNDING_TOLERANCE:
                    sale_proceeds += item[2]
    var writes := []
    for ref in deltas:
        var binding: Array = bindings[ref]
        var before = binding[0].get(binding[1], 0.0)
        if not _finite_number(before):
            return {"ok":false, "reason":"invalid_transaction"}
        if strict:
            if before < 0.0:
                return {"ok":false, "reason":"invalid_balance", "payer":ref}
            var funding: float = before + (sale_proceeds if ref[0] == "player" and allow_stall_loss else 0.0)
            if not is_finite(funding) or debits.get(ref, 0.0) > funding + ROUNDING_TOLERANCE:
                return {"ok":false, "reason":"insufficient_funds", "payer":ref}
        var after: float = before + deltas[ref]
        var permits_debt: bool = allow_private_debt and ref[0] == "city_private"
        var permits_loss: bool = allow_stall_loss and ref[0] == "player"
        if not is_finite(after) or (after < minf(0.0, before) and (strict or (not permits_debt and not permits_loss))):
            # One rounding unit may arise when adding debits computed as separate legs.
            if not is_finite(after) or before < 0.0 or after < -0.0000000001:
                return {"ok":false, "reason":"invalid_transaction"}
            after = 0.0
        writes.append([binding[0], binding[1], after])
    return {"ok":true, "writes":writes}

static func _resolve(w, ref: Array, staged: Dictionary) -> Array:
    match ref[0]:
        "player":
            if ref == actor(w.player, true):
                return [w.player, "cash"]
        "city_public":
            if ref[2] in ["funds", "treasury"] and w.cities.has(ref[1]):
                return [w.cities[ref[1]], ref[2]]
        "city_private":
            if ref[2].is_empty() and w.cities.has(ref[1]) and w.city_private.has(ref[1]):
                return [w.city_private, ref[1]]
        "npc":
            for npc in w.traders:
                if ref == actor(npc):
                    return [npc, "cash"]
        "escrow":
            if ref[1].begins_with("mr5b2a:"):
                var owner = w.get("_mr4_owner")
                if owner == null or not w._mr4_scene(owner) or owner.world != w or owner.market == null or owner.market.relay == null:
                    return []
                return owner.market.relay.binding(ref,staged.get("mr5b2a",{}))
            if ref[1].begins_with("mr5bb:") and ref[2] == "goods":
                var key: String = ref[1].trim_prefix("mr5bb:")
                if staged.get("background", {}).has(key):
                    return [staged.background[key], "reserved_goods"]
                return []
            if ref[1].begins_with("player_contract:"):
                return w._player_contracts.escrow_binding(ref, staged) if w.get("_player_contracts") != null else []
            if w.get("_warehouse") != null:
                var depot: Array = w._warehouse.escrow_binding(ref,staged)
                if not depot.is_empty():
                    return depot
            for npc in w.traders:
                var job: Dictionary = npc.get("carrier_job", {})
                if not staged.is_empty() and staged.get("npc_id") == npc.id and not npc.enroute and job.is_empty():
                    job = staged.job
                for item in commercial_jobs(job):
                    if item.get("settlement_model") == COMMERCIAL and ref[2] in ["goods", "reward"] and commercial_escrow(npc, item, ref[2]) == ref:
                        return [item, "reserved_goods" if ref[2] == "goods" else "reserved_reward"]
    return []
