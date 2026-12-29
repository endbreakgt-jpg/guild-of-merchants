extends RefCounted

const Finance = preload("res://scripts/finance_system.gd")
const HEADERS := {
    "finance_transactions": "session,seq,day,turn,phase,transaction_id,leg,reason,from_type,from_id,from_subaccount,to_type,to_id,to_subaccount,amount,city_id,pid,qty,related_id,kind,status,unit_price_ref",
    "finance_accounts_daily": "day,type,id,subaccount,opening,in,out,adjustment,closing,residual,min_intraday",
    "finance_world_daily": "day,opening,closing,player,npc,funds,treasury,escrow,boundary_in,boundary_out,adjustment,residual,private_position,cash_equivalent,private_debt,other_negative,goods_escrow,reward_escrow,external_in,external_out,storage_escrow",
    "finance_private_daily": "day,city_id,opening_position,in,out,closing_position,cash_equivalent,diagnostic_debt,min_intraday,first_debt_day,max_debt,residual",
    "finance_shadow_daily": "day,scenario,type,id,subaccount,opening,in,out,net,closing,min_intraday,required_initial,required_initial_day_end,partial",
    "finance_shadow_transactions": "session,seq,day,turn,phase,transaction_id,leg,scenario,reason,from_type,from_id,from_subaccount,to_type,to_id,to_subaccount,amount,city_id,pid,qty,related_id,kind,status,unit_price_ref"
}
const PRIVATE_PURPOSES := ["market", "market_purchase", "maintenance", "information",
    "fair_fee", "stall_buyer", "stall_fee", "stall_commission", "escort_travel"]

var opening := {}
var actual := {}
var shadow := {"V1": {}, "V2": {}}
var shadow_window := {"V1": {}, "V2": {}}
var shadow_open := {"V1": {}, "V2": {}}
var shadow_min := {"V1": {}, "V2": {}}
var shadow_end_min := {"V1": {}, "V2": {}}
var pending_quotes := {}
var partial := 0
var boundary_in := 0.0
var boundary_out := 0.0
var transaction_id := 0
var sequence := 0
var start_balances := {}
var reason_totals := {}
var current_reasons := {}
var finalized_seq := 0
var max_residual := 0.0
var max_world_residual := 0.0
var final_pending := {}
var private_stats := {}
var external_in := 0.0
var external_out := 0.0
var accounting := false

func start(w) -> void:
    opening = Finance.snapshot(w)
    start_balances = opening.duplicate()
    accounting = Finance.uses_private_finance(w.finance_mode)
    if accounting:
        shadow.clear()
    for city in w.cities:
        var ref := Finance.account("city_private", city)
        for scenario in shadow:
            shadow[scenario][ref] = 0.0

func _columns(w, trace, index: int, reason: String,
        source: Array, destination: Array, amount: float, context: Array, kind: String,
        status: String, unit_price) -> Array:
    sequence += 1
    var phase := "daily" if w._day_in_progress else "between_days"
    var values := [trace.meta.session_id, sequence, w.day, w.turn, phase, transaction_id, index,
        reason]
    values.append_array(source)
    values.append_array(destination)
    values.append_array([amount, context[0] if context.size() > 0 else "",
        context[1] if context.size() > 1 else "", context[2] if context.size() > 2 else "",
        context[3] if context.size() > 3 else "", kind, status, unit_price])
    return values

func _touch(window: Dictionary, base: Dictionary, ref: Array) -> Dictionary:
    if not window.has(ref):
        var balance: float = base.get(ref, 0.0)
        window[ref] = {"in":0.0, "out":0.0, "balance":balance, "min":balance}
    return window[ref]

func _add(window: Dictionary, base: Dictionary, changes: Dictionary, ref: Array,
        amount: float, is_income: bool) -> void:
    var row := _touch(window, base, ref)
    row["in" if is_income else "out"] += amount
    changes[ref] = changes.get(ref, 0.0) + (amount if is_income else -amount)

func _commit_window(window: Dictionary, changes: Dictionary) -> void:
    for ref in changes:
        var r: Dictionary = window[ref]
        r.balance += changes[ref]
        r.min = minf(r.min, r.balance)

func _shadow_account(ref: Array) -> Array:
    # Real escrow is tracked per job. The hypothetical book aggregates it by
    # originating city to keep its session state bounded.
    if ref[0] == "escrow":
        return Finance.account("escrow", ref[2], "city_total")
    if ref[0] == "unmodeled" and ref[2] in PRIVATE_PURPOSES and not ref[1].is_empty():
        return Finance.account("city_private", ref[1])
    return ref

func record(w, trace, legs: Array, context: Array, v2_shift: Array = [],
        per_leg_context: Array = []) -> void:
    transaction_id += 1
    var actual_change := {}
    var shadow_legs := []
    var index := 0
    for leg in legs:
        index += 1
        var amount: float = leg[2]
        if amount == 0:
            continue
        var source: Array = leg[0]
        var destination: Array = leg[1]
        var booked_source := Finance.managed(source)
        var booked_destination := Finance.managed(destination)
        var reason: String = leg[3]
        var totals: Array = current_reasons.get(reason, [0.0, 0.0, 0.0, 0])
        totals[0] += amount
        totals[3] += 1
        if booked_source:
            _add(actual, opening, actual_change, source, amount, false)
        elif booked_destination:
            boundary_in += amount
            if source[0] == "external":
                external_in += amount
            totals[1] += amount
        if booked_destination:
            _add(actual, opening, actual_change, destination, amount, true)
        elif booked_source:
            boundary_out += amount
            if destination[0] == "external":
                external_out += amount
            totals[2] += amount
        current_reasons[reason] = totals
        var kind := "actual" if booked_source and booked_destination else "boundary"
        var info := context if per_leg_context.is_empty() else per_leg_context[index - 1] as Array
        trace.row("finance_transactions", _columns(w, trace, index, reason, source,
            destination, amount, info, kind, "committed", null))
        if not accounting:
            shadow_legs.append([_shadow_account(source), _shadow_account(destination), amount, reason])
    _commit_window(actual, actual_change)
    if accounting:
        return
    _record_shadow(w, trace, "V1", shadow_legs, context, "mapped")
    var v2_legs := shadow_legs.duplicate()
    if not v2_shift.is_empty():
        v2_legs.append(v2_shift)
    _record_shadow(w, trace, "V2", v2_legs, context, "mapped")

func _record_shadow(w, trace, scenario: String, legs: Array, context: Array,
        kind: String, unit_price = null) -> void:
    var changes := {}
    var window: Dictionary = shadow_window[scenario]
    var base: Dictionary = shadow_open[scenario]
    var index := 0
    for leg in legs:
        var amount: float = leg[2]
        if amount == 0:
            continue
        index += 1
        _add(window, base, changes, leg[0], amount, false)
        _add(window, base, changes, leg[1], amount, true)
        var leg_kind := "virtual" if leg[3] == "commission_payer_shift" else kind
        var cols := _columns(w, trace, index, leg[3], leg[0], leg[1], amount,
            context, leg_kind, "committed", unit_price)
        cols.insert(7, scenario)
        trace.row("finance_shadow_transactions", cols)
    _commit_window(window, changes)
    for ref in changes:
        shadow[scenario][ref] = window[ref].balance
        shadow_min[scenario][ref] = minf(shadow_min[scenario].get(ref, 0.0), window[ref].balance)

func value_transfer(w, trace, source: Array, destination: Array, reason: String,
        unit_price: float, context: Array) -> void:
    var amount: float = unit_price * context[2]
    if not is_finite(amount) or amount <= 0.0:
        return
    transaction_id += 1
    trace.row("finance_transactions", _columns(w, trace, 1, reason, source, destination,
        amount, context, "reference", "valued", unit_price))
    if not accounting:
        _record_shadow(w, trace, "V2", [Finance.leg(source, destination, amount, reason)],
            context, "virtual", unit_price)

func commission_start(w, escrow: Array, job: Dictionary) -> void:
    pending_quotes[escrow] = w.get_mid_price(job.source_city, job.product_id)

func commission_end(w, trace, escrow: Array, job: Dictionary) -> void:
    var source := Finance.account("city_private", job.destination_city)
    var destination := Finance.account("city_private", job.source_city)
    var context := [job.source_city, job.product_id, job.quantity, escrow[1]]
    if not pending_quotes.has(escrow):
        partial += 1
        transaction_id += 1
        var cols := _columns(w, trace, 1, "commission_goods", source, destination, 0.0,
            context, "virtual", "partial_no_departure_quote", null)
        cols.insert(7, "V2")
        trace.row("finance_shadow_transactions", cols)
        return
    value_transfer(w, trace, source, destination, "commission_goods", pending_quotes[escrow], context)
    pending_quotes.erase(escrow)

func _sum(balances: Dictionary) -> float:
    var total := 0.0
    for v in balances.values():
        total += float(v)
    return total

func close_day(w, trace) -> void:
    var closing := Finance.snapshot(w)
    var accounts := opening.duplicate()
    accounts.merge(closing)
    accounts.merge(actual)
    var groups := {"player":0.0, "npc":0.0, "funds":0.0, "treasury":0.0, "escrow":0.0, "city_private":0.0}
    var cash_equivalent := 0.0
    var private_debt := 0.0
    var other_negative := 0.0
    var goods_escrow := 0.0
    var storage_escrow := 0.0
    for ref in accounts:
        var old: float = opening.get(ref, 0.0)
        var next: float = closing.get(ref, 0.0)
        var flow: Dictionary = actual.get(ref, {})
        var residual: float = next - old - flow.get("in", 0.0) + flow.get("out", 0.0)
        max_residual = maxf(max_residual, absf(residual))
        var low := minf(next, flow.get("min", old))
        # The leg replay may differ from the actual zero-clamped balance by one
        # rounding unit. Keep the residual, but avoid reporting spurious debt.
        if w.finance_mode == "finite" and old >= 0.0 and next >= 0.0 and low < 0.0 and low >= -Finance.ROUNDING_TOLERANCE:
            low = 0.0
        trace.row("finance_accounts_daily", [w.day, ref[0], ref[1], ref[2], old,
            flow.get("in", 0.0), flow.get("out", 0.0), 0, next, residual, low])
        groups[ref[2] if ref[0] == "city_public" else ref[0]] += next
        cash_equivalent += maxf(0.0, next)
        if ref[0] == "city_private":
            private_debt += maxf(0.0, -next)
            _private_day(w.day, trace, ref[1], old, next, flow, residual, low)
        else:
            other_negative += maxf(0.0, -next)
        if ref[0] == "escrow" and ref[2] == "goods":
            goods_escrow += next
        if ref[0] == "escrow" and ref[2] == "storage":
            storage_escrow += next
    var start_total := _sum(opening)
    var end_total := _sum(closing)
    var residual := end_total - start_total - boundary_in + boundary_out
    max_world_residual = maxf(max_world_residual, absf(residual))
    trace.row("finance_world_daily", [w.day, start_total, end_total, groups.player, groups.npc,
        groups.funds, groups.treasury, groups.escrow, boundary_in, boundary_out, 0, residual,
        groups.city_private, cash_equivalent, private_debt, other_negative,
        goods_escrow, groups.escrow - goods_escrow - storage_escrow, external_in, external_out, storage_escrow])
    for scenario in shadow:
        for ref in shadow[scenario]:
            var old: float = shadow_open[scenario].get(ref, 0.0)
            var next: float = shadow[scenario][ref]
            var flow: Dictionary = shadow_window[scenario].get(ref, {})
            shadow_end_min[scenario][ref] = minf(shadow_end_min[scenario].get(ref, 0.0), next)
            trace.row("finance_shadow_daily", [w.day, scenario, ref[0], ref[1], ref[2], old,
                flow.get("in",0.0), flow.get("out",0.0), next - old, next, flow.get("min", old),
                maxf(0.0, -shadow_min[scenario].get(ref, 0.0)),
                maxf(0.0, -shadow_end_min[scenario][ref]), partial if scenario == "V2" else 0])
        shadow_open[scenario] = shadow[scenario].duplicate()
        shadow_window[scenario].clear()
    for reason in current_reasons:
        var totals: Array = reason_totals.get(reason, [0.0, 0.0, 0.0, 0])
        for i in totals.size():
            totals[i] += current_reasons[reason][i]
        reason_totals[reason] = totals
    current_reasons.clear()
    finalized_seq = sequence
    opening = closing
    actual.clear()
    boundary_in = 0.0
    boundary_out = 0.0
    external_in = 0.0
    external_out = 0.0

func _private_day(day: int, trace, city: String, old: float, next: float, flow: Dictionary,
        residual: float, low: float) -> void:
    var stats: Dictionary = private_stats.get(city, {"min_position":old, "first_debt_day":null})
    stats.min_position = minf(stats.min_position, low)
    if low < 0.0 and stats.first_debt_day == null:
        stats.first_debt_day = day
    stats.max_debt = maxf(0.0, -stats.min_position)
    private_stats[city] = stats
    trace.row("finance_private_daily", [day, city, old, flow.get("in",0.0), flow.get("out",0.0), next,
        maxf(0.0,next), maxf(0.0,-next), low, stats.first_debt_day, stats.max_debt, residual])

func _rows(state: Dictionary) -> Array:
    var rows := []
    for ref in state:
        rows.append({"account":ref, "value":state[ref]})
    return rows

func unfinished(w) -> Dictionary:
    var closing := Finance.snapshot(w)
    var residual := _sum(closing) - _sum(opening) - boundary_in + boundary_out
    return {"day":w.day, "after_finalized_seq":finalized_seq, "transactions_through_seq":sequence,
        "reasons":current_reasons.duplicate(true), "external_in":external_in, "external_out":external_out, "last_finalized_opening":_rows(opening),
        "actual_closing":_rows(closing), "actual_flows":_rows(actual), "boundary_in":boundary_in,
        "boundary_out":boundary_out, "residual":residual, "V1":_rows(shadow_window.V1),
        "V2":_rows(shadow_window.V2)}

func report(pending: Dictionary) -> Dictionary:
    return {"shadow_applicable":not accounting, "private_stats":private_stats,
        "baseline":_rows(start_balances), "last_finalized":_rows(opening),
        "reason_totals_fields":["total","boundary_in","boundary_out","count"], "reasons":reason_totals,
        "max_daily_account_residual":max_residual, "max_daily_world_residual":max_world_residual,
        "V1_min_intraday":_rows(shadow_min.V1), "V2_min_intraday":_rows(shadow_min.V2),
        "V1_min_day_end":_rows(shadow_end_min.V1), "V2_min_day_end":_rows(shadow_end_min.V2),
        "partial_arrivals":partial, "pending_quotes":_rows(pending_quotes), "unfinished":pending}
