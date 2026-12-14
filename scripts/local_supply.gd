extends RefCounted
## One forward physical ledger per city. No order, price or World mutations.
const F = preload("res://scripts/purpose_order_forecast.gd")
const D = preload("res://scripts/purpose_order_demand.gd")
const MODE := "local_supply_v1"
const POLICY := "local_supply_v1/nominal-hold/max-tomorrow-opening/1"

var pools := {}
var stages := [[], [], [], [], []]
var dated := []
var incoming := []
var milestones := {}
var terminal := []
var base := {}
var recipes := {}
var cycles := []
var elapsed := 0
var horizon := 0
var trace := []
var last_trace := [{}, {}, {}, {}, {}, {}, {}]
var detail := false


func configure(city: String, model: Dictionary, maintenance: Dictionary, demand: Dictionary,
        physical: Dictionary, ranking: Dictionary, deliveries: Dictionary, day: int,
        terms: Dictionary, observe: bool) -> bool:
    detail = observe
    for pid in demand:
        var term: Dictionary = terms[pid]
        var end: int = term.lead + term.window
        horizon = maxi(horizon, end)
        if term.lead < 1 or term.window < 1 or horizon > F.MAX_FORECAST or day > D.MAX_DAY - maxi(horizon, 90):
            return false
        var row: Dictionary = physical.get(pid, {})
        var calendar := F._calendar(demand[pid], true)
        var pool := {"pid": pid, "free": maxf(0, row.get("free", 0) - row.get("handoff", 0)),
            "own": row.get("assigned", {}).duplicate(), "eta": {}, "local": 0.0, "calendar": calendar,
            "receipts": F._receipts(deliveries.get(pid, []), day, end, demand[pid]),
            "rank": ranking[pid], "end": end, "lead": term.lead, "held": 0.0,
            "phases": [], "buyers": {}, "supply": 0.0}
        pools[pid] = pool
        for buyer in demand[pid]:
            pool.buyers[buyer] = {"empty": false, "end_owned": 0.0, "log": [], "free": 0.0,
                "assigned": 0.0, "arrivals": 0.0, "local": 0.0}
    for id in model.maintenance:
        var rule: Dictionary = model.maintenance[id]
        if rule.city_id == city:
            var state: Dictionary = maintenance[id]
            cycles.append({"rule": rule, "due": state.next_due_day - day,
                "prior": state.cycle_fulfilled if state.cycle_started else rule.quantity})
    for id in model.base:
        if model.base[id].city_id == city:
            base[id] = model.base[id]
    for id in model.recipes:
        var r: Dictionary = model.recipes[id]
        if r.city_id == city and r.nominal > 0:
            recipes[id] = r
    var outputs := {}
    for rule in base.values():
        for pid in rule.outputs:
            outputs[pid] = true
    for rule in recipes.values():
        outputs[rule.product_id] = true
    for pool in pools.values():
        var calendar: Dictionary = pool.calendar
        pool.phases = calendar.regular
        # Isolated final consumption cannot feed any production or other buyer.
        if not detail and pool.buyers.size() == 1 and not outputs.has(pool.pid) and pool.receipts.is_empty():
            var buyer: String = pool.buyers.keys()[0]
            var items: Array = demand[pool.pid][buyer]
            if not items.is_empty() and items[0].stage >= 3 and items.all(func(item): return item.stage == items[0].stage):
                terminal.append([pool, buyer, items[0].stage])
                continue
        if not calendar.dated.is_empty():
            dated.append(pool)
        if not pool.receipts.is_empty():
            incoming.append(pool)
        milestones.get_or_add(pool.lead, []).append(pool)
        milestones.get_or_add(pool.end, []).append(pool)
        if pool.lead != D.POLICY.small_days and pool.end != D.POLICY.small_days:
            milestones.get_or_add(D.POLICY.small_days, []).append(pool)
        for stage in range(5):
            if not calendar.regular[stage].is_empty() or (stage in [0, 3] and not calendar.dated.is_empty()):
                stages[stage].append(pool)
    return true


func _consume(p: Dictionary, buyer: String, stage: int, until: int) -> void:
    var b: Dictionary = p.buyers[buyer]
    var own: float = p.own.get(buyer, 0.0)
    var free: float = p.free
    var calendar: Dictionary = p.calendar
    var regular: float = calendar.regular[stage].get(buyer, 0.0)
    var end: int = p.end
    var lead: int = p.lead
    var record_until: int = until if b.get("extend", true) else end
    var log_rows: Array = b.log
    for date in range(elapsed + 1, until + 1):
        var q := regular
        if calendar.dated.has(date):
            q = F._phases(calendar, date)[stage][buyer]
        if q > 0:
            var assigned := minf(q, own)
            var opening := minf(maxf(0, q - assigned), free)
            own -= assigned
            free -= opening
            if date <= end:
                p.held += opening
                b.free += opening
                b.assigned += assigned
            if date <= record_until:
                log_rows.append([date, stage, q, assigned + opening])
        if date == lead:
            b.empty = free + own <= D.EPSILON
        if date == end:
            b.end_owned = own
        if date == D.POLICY.small_days:
            b["small_owned"] = own
    p.free = free
    p.own[buyer] = own
    p.eta[buyer] = 0.0
    p.phases = F._phases(calendar, until)



func _allocate(p: Dictionary, stage: int, taken: Dictionary) -> void:
    var phase: Dictionary = p.phases[stage]
    if phase.is_empty():
        return
    var limits := {}
    if p.buyers.size() > 1 and p.free + p.local > F.EPS:
        limits = F._stock_for_phase(p.phases, stage, p.own, p.eta, p.rank, p.free + p.local)
    for buyer in phase:
        var q: float = phase[buyer]
        var own := minf(q, p.own.get(buyer, 0))
        var eta := minf(q - own, p.eta.get(buyer, 0))
        var allowed: float = p.free + p.local if p.buyers.size() == 1 else limits.get(buyer, 0)
        var shared := minf(maxf(0, q - own - eta), allowed)
        var opening := minf(shared, p.free)
        var made := minf(p.local, maxf(0, shared - opening))
        p.own[buyer] = p.own.get(buyer, 0.0) - own
        p.eta[buyer] = p.eta.get(buyer, 0.0) - eta
        p.free -= opening
        p.local -= made
        var allocated := own + eta + opening + made
        var b: Dictionary = p.buyers[buyer]
        if elapsed <= p.end:
            p.held += opening
            b.free += opening
            b.local += made
            b.assigned += own
            b.arrivals += eta
        if elapsed <= p.end or b.get("extend", true):
            b.log.append([elapsed, stage, q, allocated])
        if stage <= 2:
            taken.get_or_add(buyer, {})[p.pid] = allocated
        if detail:
            _record(stage, p.pid, buyer, [q, own, eta, opening, made])


func _equipment(taken: Dictionary) -> Dictionary:
    var equipment := {}
    for cycle in cycles:
        var r: Dictionary = cycle.rule
        if elapsed == cycle.due:
            cycle.prior = 0.0
            cycle.due += r.period
        cycle.prior += taken.get("industry:" + r.placement, {}).get(r.product_id, 0.0)
        var minimum: float = ProductionSystem.POLICY.minimum_equipment
        var coef: float = minimum + (1 - minimum) * minf(1, cycle.prior / r.quantity)
        equipment[r.placement] = minf(equipment.get(r.placement, 1), coef)
    return equipment


func _output(pid: String, qty: float) -> void:
    if pools.has(pid):
        var p: Dictionary = pools[pid]
        p.local += qty
        if elapsed <= p.end:
            p.supply += qty


func _produce(stage: int, equipment: Dictionary, taken: Dictionary) -> void:
    var rules := base if stage == 1 else recipes
    for id in rules:
        var r: Dictionary = rules[id]
        var place: String = id if stage == 1 else r.placement
        var buyer := "industry:" + place
        var cap: float = equipment.get(place, 1.0)
        var rate := cap
        var inputs: Dictionary = r.supplements if stage == 1 else r.inputs
        for pid in inputs:
            # Stage claim sums all recipes sharing this placement/input.
            var total: float = pools[pid].phases[stage][buyer]
            rate = minf(rate, taken[buyer][pid] / total)
        if stage == 1:
            var actual: float = cap * r.self_supply + (1 - r.self_supply) * rate
            for pid in r.outputs:
                _output(pid, r.outputs[pid] * actual)
        else:
            _output(r.product_id, r.nominal * rate)
        if detail:
            _record(stage + 4, id, "", [cap, rate])


# Consecutive equal rows only. No approximation or dropped idle days.
func _record(stage: int, id: String, buyer: String, values: Array) -> void:
    var by_buyer: Dictionary = last_trace[stage].get_or_add(id, {})
    var prior: Array = by_buyer.get(buyer, [])
    if not prior.is_empty() and prior[1] == elapsed - 1 and prior[5] == values:
        prior[1] = elapsed
        return
    var entry := [elapsed, elapsed, stage, id, buyer, values]
    by_buyer[buyer] = entry
    trace.append(entry)


func advance(until: int) -> void:
    if until <= elapsed:
        return
    for entry in terminal:
        _consume(entry[0], entry[1], entry[2], until)
    while elapsed < until:
        elapsed += 1
        for p in dated:
            p.phases = F._phases(p.calendar, elapsed)
        for p in incoming:
            for buyer in p.receipts:
                p.eta[buyer] = p.eta.get(buyer, 0.0) + p.receipts[buyer].scheduled.get(elapsed, 0)
        var equipment := {}
        for stage in range(5):
            var taken := {}
            for p in stages[stage]:
                _allocate(p, stage, taken)
            if stage == 0:
                equipment = _equipment(taken)
            elif stage <= 2:
                _produce(stage, equipment, taken)
        for p in milestones.get(elapsed, []):
            for buyer in p.buyers:
                var b: Dictionary = p.buyers[buyer]
                var owned: float = p.own.get(buyer, 0) + p.eta.get(buyer, 0)
                if elapsed == p.lead:
                    b.empty = p.free + p.local + owned <= D.EPSILON
                owned += p.receipts.get(buyer, {}).get("scheduled", {}).get(elapsed + 1, 0)
                if elapsed == p.end:
                    b.end_owned = owned
                if elapsed == D.POLICY.small_days:
                    b["small_owned"] = owned


func protect(rows: Dictionary) -> void:
    for pid in pools:
        if rows.has(pid):
            var r: Dictionary = rows[pid]
            r.protected = maxf(r.protected, minf(r.free - r.handoff, pools[pid].held))


# Only additional purchases use suppressed demand. Never recycle a held input.
func project(day: int, demand: Dictionary, terms: Dictionary, physical: Dictionary) -> Dictionary:
    var result := {}
    var small := []
    for pid in pools:
        var p: Dictionary = pools[pid]
        var term: Dictionary = terms[pid]
        result[pid] = {}
        for buyer in p.buyers:
            var b: Dictionary = p.buyers[buyer]
            var planned := 0.0
            var reasons := {}
            for item in demand[pid][buyer]:
                if item.stage == 2:
                    planned += item.qty
                if item.qty > 0:
                    reasons[item.reason] = true
            var r := {"requested": 0.0, "deficit": 0.0, "lead_requested": 0.0, "lead_deficit": 0.0,
                "first_short": null, "lead_empty": b.empty, "reasons": reasons.keys(), "end_owned": b.end_owned,
                "assigned": b.assigned, "local": b.local, "free": b.free, "arrivals": b.arrivals,
                "local_total": p.supply, "small_net": null, "small_lot": false, "processing": planned,
                "eta": p.receipts.get(buyer, {})}
            for entry in b.log:
                if entry[0] > p.end:
                    break
                var qty: float = planned if entry[1] == 2 else entry[2]
                var missing := maxf(0, qty - entry[3])
                r.requested += qty
                r.deficit += missing
                if missing > D.EPSILON and r.first_short == null:
                    r.first_short = day + entry[0]
                if entry[0] <= p.lead:
                    r.lead_requested += qty
                    r.lead_deficit += missing
            r["raw"] = maxf(0, r.deficit - b.end_owned)
            if not F.Stock.quantity(r.raw) or r.raw > F.MAX_QUANTITY:
                return {}
            r["trigger"] = r.lead_deficit > D.EPSILON or (b.empty and r.raw > D.EPSILON)
            var active: bool = r.trigger or term.open.has(buyer)
            r["qty"] = floori(r.raw) if active else 0
            var owned: float = physical.get(pid, {}).get("assigned", {}).get(buyer, 0)
            b["extend"] = active and not term.fresh and r.raw > D.EPSILON and r.raw < 1.0 \
                and owned + r.eta.get("valid", 0) < 1 and p.end <= D.POLICY.small_days
            if b.extend:
                small.append([p.end, b, r])
            result[pid][buyer] = r
    if not small.is_empty():
        advance(D.POLICY.small_days)
    for request in small:
        var b: Dictionary = request[1]
        var r: Dictionary = request[2]
        var deficit: float = r.deficit
        for entry in b.log:
            if entry[0] > request[0] and entry[0] <= D.POLICY.small_days:
                deficit += maxf(0, (r.processing if entry[1] == 2 else entry[2]) - entry[3])
        r.small_net = maxf(0, deficit - b.small_owned)
        if r.small_net >= 1.0 - D.EPSILON:
            r.qty = 1
            r.small_lot = true
    return result
