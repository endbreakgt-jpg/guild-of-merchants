extends RefCounted

const Finance = preload("res://scripts/finance_system.gd")
const MODES := ["off", "travel", "basic", "extended"]
const DEFAULTS := {"mode":"off", "stay_cost":1.0, "extra_period":7,
    "extra_threshold":500.0, "extra_rate":0.02, "extra_cap":20.0}

static func nonnegative(value: Variant) -> bool:
    return (value is int or value is float) and is_finite(float(value)) and value >= 0.0

static func valid_settings(settings: Variant) -> bool:
    if not settings is Dictionary or settings.get("mode") not in MODES:
        return false
    var period = settings.get("extra_period")
    if not nonnegative(period) or period < 1 or period > 2147483647 or period != floorf(period):
        return false
    for field in ["stay_cost", "extra_threshold", "extra_rate", "extra_cap"]:
        if not nonnegative(settings.get(field)):
            return false
    return true

static func valid_cost(cost: Variant) -> bool:
    if not cost is Dictionary:
        return false
    for key in ["quoted", "paid", "private_paid", "public_paid"]:
        if not nonnegative(cost.get(key)):
            return false
    return cost.paid <= cost.quoted and absf(cost.private_paid + cost.public_paid - cost.paid) <= 0.000000001

# Cap all components together. Put the rounding remainder in the last positive leg.
static func travel_payment(npc: Dictionary, legs: Array, quote: float) -> Dictionary:
    if not is_finite(float(npc.cash)) or not nonnegative(quote):
        return {}
    var last := -1
    for i in legs.size():
        if not nonnegative(legs[i][2]) or legs[i][0] != Finance.actor(npc):
            return {}
        if legs[i][2] > 0.0:
            last = i
    var paid := minf(maxf(0.0, npc.cash), quote)
    var paid_private := 0.0
    var remaining := paid
    var actual := []
    if paid > 0.0:
        for i in legs.size():
            var leg: Array = legs[i]
            if leg[2] == 0.0:
                continue
            var amount := remaining if i == last else minf(remaining, leg[2] * (paid / quote))
            remaining -= amount
            actual.append(Finance.leg(leg[0], leg[1], amount, leg[3]))
            if leg[1][0] == "city_private":
                paid_private += amount
    return {"legs":actual, "quoted":quote, "paid":paid,
        "private_paid":paid_private, "public_paid":paid - paid_private}

static func extra_charge(cash: float, settings: Dictionary) -> float:
    if settings.extra_rate == 0.0:
        return 0.0
    return minf(settings.extra_cap, maxf(0.0, cash - settings.extra_threshold) * settings.extra_rate)

static func stay(w, settings: Dictionary) -> void:
    for npc in w.traders:
        if npc.enroute or not w.cities.has(npc.city):
            continue
        if not _pay_service(w, npc, settings.stay_cost, "npc_stay_service"):
            continue
        if settings.mode == "extended" and w.day % int(settings.extra_period) == 0:
            _pay_service(w, npc, extra_charge(npc.cash, settings), "npc_extra_service")

static func _pay_service(w, npc: Dictionary, quote: float, reason: String) -> bool:
    if not is_finite(float(npc.cash)) or not nonnegative(quote):
        return false
    if quote <= 0.0:
        return true
    var cash: float = npc.cash
    var paid := minf(maxf(0.0, cash), quote)
    if paid > 0.0:
        var leg := Finance.leg(Finance.actor(npc), Finance.private_account(npc.city), paid, reason)
        if not w._real_settle([leg], [npc.city]):
            return false
    if w._trace.active:
        var cost := {"quoted":quote, "paid":paid, "private_paid":paid, "public_paid":0.0}
        w._trace.npc_recirculation_payment(w.day, npc, npc.city, reason, "", cost, cash)
    return true
