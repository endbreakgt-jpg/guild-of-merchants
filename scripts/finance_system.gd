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
        if npc.enroute and job.get("movement_kind") == "commission":
            balances[escrow(npc, job)] = float(job.reserved_reward)
    return balances

static func managed(ref: Array) -> bool:
    return ref[0] in ["player", "npc", "city_public", "escrow"]

static func _finite_number(value) -> bool:
    return (value is float or value is int) and is_finite(float(value))

static func _valid_account(ref) -> bool:
    if not ref is Array or ref.size() != 3:
        return false
    if not ref[0] is String or not ref[1] is String or not ref[2] is String:
        return false
    if ref[0] == "unmodeled":
        return not ref[2].is_empty()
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
            if ref == opening_escrow:
                return true
            for npc in w.traders:
                var job: Dictionary = npc.get("carrier_job", {})
                if npc.enroute and job.get("movement_kind") == "commission" and escrow(npc, job) == ref:
                    return true
    return false
