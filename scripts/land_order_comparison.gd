extends RefCounted

const Trial = preload("res://scripts/economy_market_trial.gd")
const POLICIES := ["floor_v1", "durable30_v1", "durable90_v1", "reorder_floor_v1", "reorder_lot_v1"]
const ARRIVALS := ["policy_default", "legacy_total"]
const EXACT_LIMIT := 9007199254740992.0

var mode: String
var eta_mode: String
var distances := {}
var cities_by_distance := []
var horizon := 0


func _init(w, quantity_policy: String, arrival_policy: String) -> void:
    mode = quantity_policy
    eta_mode = arrival_policy
    if not reorders():
        horizon = 30 if mode == "durable30_v1" else 90
        return
    horizon = 90 if mode == "reorder_lot_v1" else 5
    var cities: Array = Trial.sorted_keys(w.cities)
    cities_by_distance = cities
    # Precompute directed distances from the actual road graph once per trial.
    for src in cities:
        distances[src] = {src: 0}
        for dst in w.adj.get(src, []):
            var days: int = w._route_days(src, dst)
            if days > 0:
                distances[src][dst] = days
    for via in cities:
        for src in cities:
            if not distances[src].has(via):
                continue
            for dst in distances[via]:
                var distance: int = distances[src][via] + distances[via][dst]
                if distance < distances[src].get(dst, 1 << 52):
                    distances[src][dst] = distance
    for src in cities:
        for distance in distances[src].values():
            horizon = maxi(horizon, distance + 6)


func reorders() -> bool:
    return mode in ["reorder_floor_v1", "reorder_lot_v1"]


func attach(w, forecast: Dictionary, incoming: Dictionary) -> bool:
    var dated: Dictionary = w._market_trial.land_dated_requirements(w.day, w.price, horizon)
    if not dated.ok:
        return false
    for city in forecast:
        for product in forecast[city]:
            var row: Dictionary = forecast[city][product]
            var profile := {
                "day": w.day, "horizon": horizon,
                "daily_demand": row.household_daily_average + row.industry_max_input + row.supplement_daily + row.business_daily + row.public_daily,
                "daily_supply": row.S / float(row.h),
                "maintenance": dated.maintenance.get(city, {}).get(product, {}),
                "repayment": dated.repayment.get(city, {}).get(product, {}),
            }
            var lead := lead_time(w, forecast, city, product) if reorders() else {}
            var control := controls(row, profile, lead)
            if not control.ok:
                return false
            row["comparison"] = control.data
            update(row, incoming.get(city, {}).get(product, {}))
            if not Trial.quantity_valid(row.additional_need) or row.additional_need >= EXACT_LIMIT:
                return false
    return true


func lead_time(w, forecast: Dictionary, dst: String, product: String) -> Dictionary:
    var result := {"L": forecast[dst][product].h, "kind": "unknown", "source": null, "days": null}
    if w.products[product].size > 30:
        return result
    var best_days := 1 << 52
    var structural_days := best_days
    var structural: Variant = null
    for src in cities_by_distance:
        if src == dst or not distances[src].has(dst):
            continue
        var row: Dictionary = forecast[src][product]
        if not row.registered:
            continue
        var days: int = distances[src][dst]
        # Use the baseline protection even for cities already evaluated today.
        if days < best_days and floorf(maxf(0.0, row.stock - row.acceptance_target)) >= 1.0:
            best_days = days
            result = {"L": days + 1, "kind": "stock", "source": src, "days": days}
        if days < structural_days and maxf(0.0, row.S - row.P) >= 1.0:
            structural_days = days
            structural = src
    if result.kind == "unknown" and structural != null:
        return {"L": structural_days + 1, "kind": "structural", "source": structural, "days": structural_days}
    return result


func controls(row: Dictionary, profile: Dictionary, lead: Dictionary) -> Dictionary:
    var lot_days := 30 if mode == "durable30_v1" else 90
    var fresh: bool = row.h == 2
    var has_lot := mode != "reorder_floor_v1"
    var long_net: Variant = null
    var eligible := false
    if has_lot and not fresh:
        var demand: float = profile.daily_demand * lot_days
        for field in ["maintenance", "repayment"]:
            for date in profile[field]:
                if int(date) <= lot_days:
                    demand += profile[field][date]
        long_net = maxf(0.0, demand - profile.daily_supply * lot_days)
        eligible = demand > 0 and long_net >= 1.0
    var result := {
        "profile": profile, "R_base": maxf(0.8 * row.T, row.N), "K_base": maxf(row.T, row.N),
        "A_base": maxf(row.T, row.N), "lot_days": lot_days if has_lot else null,
        "long_net": long_net, "lot_eligible": eligible, "lead": lead if reorders() else null,
        "W": null, "safe": null, "ROP": null, "U": null,
    }
    if reorders():
        var lead_days: int = lead.L
        var window := 1 if fresh else clampi(lead_days, 1, 5)
        if lead_days < 1 or lead_days + window > profile.horizon:
            return {"ok": false}
        var safe := 0.0 if fresh else maxf(0.0, profile.daily_demand - profile.daily_supply)
        var peaks := _peaks(profile, lead_days, lead_days + window, {}, 0)
        result.merge({"W": window, "safe": safe, "ROP": safe + peaks.lead, "U": safe + peaks.end}, true)
    return {"ok": true, "data": result}


static func _peaks(profile: Dictionary, lead: int, end: int, known: Dictionary, immediate: int) -> Dictionary:
    var balance := 0.0
    var lead_peak := 0.0
    var end_peak := 0.0
    var arrived := immediate
    var net: float = profile.daily_demand - profile.daily_supply
    for offset in range(1, end + 1):
        var key := str(offset)
        balance += net + profile.maintenance.get(key, 0.0) + profile.repayment.get(key, 0.0)
        var deficit := balance - arrived
        if offset <= lead:
            lead_peak = maxf(lead_peak, deficit)
        end_peak = maxf(end_peak, deficit)
        arrived += int(known.get(key, 0))
    return {"lead": lead_peak, "end": end_peak, "arrived": arrived}


func update(row: Dictionary, planned: Dictionary) -> void:
    var basis: Dictionary = row.comparison
    row.source_protection_target = maxf(basis.K_base, 1.0) if basis.lot_eligible else basis.K_base
    row.exportable_surplus = maxf(0.0, row.stock - row.source_protection_target)
    row.sell_floor = floori(row.exportable_surplus)
    var need: float = maxf(0.0, basis.R_base - row.stock - row.incoming_total)
    var raw_need: Variant = null
    var cap: Variant = null
    var reached: Variant = null
    var unknown: Variant = null
    var after_window: Variant = null
    var dated: Variant = null
    var today: Variant = null
    var lot_incoming: int = row.incoming_total
    if reorders():
        var lead_days: int = basis.lead.L
        var end: int = lead_days + basis.W
        var total: int = row.incoming_total if eta_mode == "legacy_total" else 0
        dated = planned.get("dated", {})
        unknown = planned.get("unknown", 0)
        var offsets := {}
        today = 0
        after_window = 0
        for date in dated:
            var offset: int = int(date) - int(basis.profile.day)
            if offset < 0:
                unknown += dated[date]
            elif offset == 0:
                today += dated[date]
            elif offset > end:
                after_window += dated[date]
            else:
                offsets[str(offset)] = dated[date]
        # A due-today receipt follows today's core, so it is available
        # for the first future core and is counted once in the ending position.
        var peaks := _peaks(basis.profile, lead_days, end, offsets if eta_mode == "policy_default" else {},
            int(today) if eta_mode == "policy_default" else total)
        reached = basis.U > basis.safe and row.stock <= basis.safe + peaks.lead
        raw_need = maxf(0.0, basis.safe + peaks.end - row.stock) if reached else 0.0
        cap = maxf(0.0, basis.U - row.stock - peaks.arrived - (unknown if eta_mode == "policy_default" else 0))
        need = minf(raw_need, cap)
        lot_incoming = row.incoming_confirmed if eta_mode == "policy_default" else row.incoming_total
    row.additional_need = need
    row.buy_floor = floori(need)
    var lot: bool = basis.lot_eligible and row.buy_floor == 0 and need > 0.0 and row.stock + lot_incoming < 1.0
    row["buy_qty"] = 1 if lot else row.buy_floor
    var reason := "floor"
    if lot:
        reason = "durable_lot"
    elif reorders() and not reached:
        reason = "reorder_not_reached"
    elif reorders() and raw_need > need:
        reason = "late_incoming"
    elif row.buy_floor == 0:
        reason = "below_integer" if need > 0.0 else "no_need"
    basis["decision"] = {
        "raw_need": raw_need, "end_cap": cap, "reached": reached, "confirmed_dated": dated,
        "today_ending": today, "unknown_or_overdue": unknown, "outside_window": after_window,
        "need": need, "buy_qty": row.buy_qty, "sell_qty": row.sell_floor, "reason": reason,
    }


static func add_arrival(incoming: Dictionary, entry: Dictionary) -> void:
    if entry.kind != "confirmed":
        return
    var row: Dictionary = incoming[entry.dst][entry.product]
    if entry.eta == null:
        row["unknown"] = row.get("unknown", 0) + entry.qty
    else:
        var dated: Dictionary = row.get_or_add("dated", {})
        var key := str(int(entry.eta))
        dated[key] = dated.get(key, 0) + entry.qty


func valid(w, forecast: Dictionary, city: String, product: String, row: Dictionary, day: int) -> bool:
    if not row.get("comparison") is Dictionary or not row.comparison.get("profile") is Dictionary:
        return false
    if row.incoming_total != row.incoming_confirmed + row.incoming_provisional \
        or not Trial.integer_valid(row.incoming_confirmed, 0, 9007199254740991) \
        or not Trial.integer_valid(row.incoming_provisional, 0, 9007199254740991):
        return false
    var profile: Dictionary = row.comparison.profile
    var daily_demand: float = row.household_daily_average + row.industry_max_input + row.supplement_daily + row.business_daily + row.public_daily
    if profile.size() != 6 or profile.get("day") != day or profile.get("horizon") != horizon \
        or profile.get("daily_demand") != daily_demand or profile.get("daily_supply") != row.S / float(row.h) \
        or row.S != w._market_trial._nominal[city][product].s * row.h:
        return false
    for column in ["maintenance", "repayment"]:
        var offsets: Variant = profile.get(column)
        if not offsets is Dictionary:
            return false
        var short_total := 0.0
        for key in offsets:
            if not key is String or not key.is_valid_int() or str(int(key)) != key \
                or not Trial.integer_valid(int(key), 1, horizon) or not Trial.quantity_valid(offsets[key]):
                return false
            if int(key) <= row.h:
                short_total += offsets[key]
        var expected: float = row[column]
        if absf(short_total - expected) > Trial.ROUNDING_EPSILON:
            return false
    if absf(row.P - (daily_demand * row.h + row.repayment + row.maintenance)) > Trial.ROUNDING_EPSILON \
        or row.replenishment_target != maxf(0.8 * row.T, row.N) or row.acceptance_target != maxf(row.T, row.N):
        return false
    var lead := lead_time(w, forecast, city, product) if reorders() else {}
    var expected_control := controls(row, profile, lead)
    if not expected_control.ok or not row.comparison.get("decision") is Dictionary:
        return false
    # Exact JSON sorts sparse dates lexically. The sum can consequently
    # differ by a few ULPs from the saved live accumulation order.
    if expected_control.data.long_net != null:
        var recorded: Variant = row.comparison.get("long_net")
        if not Trial.quantity_valid(recorded) or absf(expected_control.data.long_net - recorded) > Trial.ROUNDING_EPSILON:
            return false
        expected_control.data.long_net = recorded
        expected_control.data.lot_eligible = recorded >= 1.0
    var planned := {}
    if reorders():
        var dates: Variant = row.comparison.decision.get("confirmed_dated")
        var unknown: Variant = row.comparison.decision.get("unknown_or_overdue")
        if not dates is Dictionary or not Trial.integer_valid(unknown, 0, row.incoming_confirmed):
            return false
        var dated_sum := 0
        var overdue := 0
        for key in dates:
            if not key is String or not key.is_valid_int() or str(int(key)) != key \
                or not Trial.integer_valid(int(key), 0, 9007199254740991) \
                or not Trial.integer_valid(dates[key], 1, row.incoming_confirmed):
                return false
            dated_sum += int(dates[key])
            if int(key) < day:
                overdue += int(dates[key])
        if unknown < overdue or dated_sum + int(unknown) - overdue != row.incoming_confirmed:
            return false
        planned = {"dated": dates, "unknown": int(unknown) - overdue}
    var evaluated := row.duplicate()
    evaluated.comparison = expected_control.data
    update(evaluated, planned)
    return evaluated == row
