extends RefCounted
## MR-1 partitions the existing physical balance. Reservations are bounds on free stock.

const MODE := "purpose_stock_v1"
const POLICY := "purpose_priority_20261210_prefix_v1"
const PRIORITY_PATH := "res://data/economy_v1/mr/purpose_priority.csv"
const HORSE := "PR081"
const EPSILON := 0.000000001
const CROSS_CITY := ["household", "business", "public"]

var priority := {}
var placements := {}
var placement_inputs := {}
var rows := {}


static func read_priority(source: String, products: Dictionary) -> Dictionary:
    var lines := source.strip_edges().split("\n")
    if lines.is_empty() or lines[0].strip_edges() != "product_id,priority":
        return {}
    var result := {}
    for i in range(1, lines.size()):
        var fields := lines[i].strip_edges().split(",")
        if fields.size() != 2:
            return {}
        var pid := fields[0]
        if result.has(pid) or not products.has(pid) or pid == HORSE or products[pid].initial_flow != "A":
            return {}
        var p: Dictionary = products[pid]
        var expected := []
        if p.household_candidate:
            expected.append("H")
        if p.processing_input or p.business_requirement:
            expected.append("I")
        if p.public_or_service_requirement:
            expected.append("P")
        var order := fields[1]
        if order.is_empty() or order.length() != expected.size():
            return {}
        for category in order:
            if not expected.has(category):
                return {}
            expected.erase(category)
        result[pid] = order
    for pid in products:
        if pid != HORSE and products[pid].initial_flow == "A" and not result.has(pid):
            return {}
    return result


func initialize(catalog: Dictionary, quantities: Dictionary, source: String, inputs: Dictionary) -> bool:
    priority = read_priority(source, catalog.products)
    if priority.is_empty():
        return false
    placement_inputs = inputs
    for table in [catalog.base_placements, catalog.processing_placements]:
        for id in table:
            if placements.has(id):
                return false
            placements[id] = table[id].city_id
    for city in quantities:
        rows[city] = {}
        for pid in quantities[city]:
            rows[city][pid] = {"free": quantities[city][pid], "assigned": {}, "last_used": {},
                "protected": 0.0, "handoff": 0.0}
    return valid(quantities)


func fork():
    var candidate = get_script().new()
    candidate.priority = priority
    candidate.placements = placements
    candidate.placement_inputs = placement_inputs
    candidate.rows = rows.duplicate(true)
    return candidate


static func category(purpose: String) -> String:
    if purpose == "household":
        return "H"
    if purpose == "public":
        return "P"
    return "I"


func eligible(city: String, pid: String, purpose: String) -> bool:
    if not purpose in CROSS_CITY:
        if not purpose.begins_with("industry:"):
            return false
        var id := purpose.trim_prefix("industry:")
        if placements.get(id) != city or not placement_inputs.get(id, {}).has(pid):
            return false
    return category(purpose) in priority.get(pid, "")


static func quantity(value: Variant) -> bool:
    return (value is int or value is float) and is_finite(value) and value >= 0.0


func valid(quantities: Dictionary) -> bool:
    if quantities.size() != rows.size():
        return false
    for city in quantities:
        if not rows.get(city) is Dictionary or quantities[city].size() != rows[city].size():
            return false
        for pid in quantities[city]:
            var row: Variant = rows[city].get(pid)
            if not priority.has(pid) or not quantity(quantities[city][pid]) or not row is Dictionary or row.size() != 5:
                return false
            for key in ["free", "protected", "handoff"]:
                if not quantity(row.get(key)):
                    return false
            if not row.get("assigned") is Dictionary or not row.get("last_used") is Dictionary:
                return false
            if row.handoff != 0.0 or row.protected + row.handoff > row.free:
                return false
            for purpose in row.assigned:
                if not purpose is String or not eligible(city, pid, purpose) or not quantity(row.assigned[purpose]):
                    return false
            for purpose in row.last_used:
                var day: Variant = row.last_used[purpose]
                if not purpose is String or not eligible(city, pid, purpose) or not quantity(day) or floor(day) != day:
                    return false
            var sum := total(row)
            if not quantity(sum) or absf(sum - quantities[city][pid]) > EPSILON:
                return false
    return true


static func total(row: Dictionary) -> float:
    var result: float = row.free
    var keys: Array = row.assigned.keys()
    keys.sort()
    for key in keys:
        result += row.assigned[key]
    return result


func restore(state: Variant, quantities: Dictionary, day: int, start_day: int):
    if not state is Dictionary or state.size() != 2 or state.get("day") != day or not state.get("rows") is Dictionary:
        return null
    var candidate = fork()
    candidate.rows = state.rows.duplicate(true)
    if not candidate.valid(quantities):
        return null
    for city in candidate.rows:
        for row in candidate.rows[city].values():
            for purpose in row.last_used:
                var last: int = int(row.last_used[purpose])
                if last <= start_day or last > day:
                    return null
                row.last_used[purpose] = last
    return candidate


func view(city: String, pid: String) -> Dictionary:
    var row: Dictionary = rows.get(city, {}).get(pid, {})
    if row.is_empty():
        return {"registered": false, "circulating": priority.has(pid)}
    var result := row.duplicate(true)
    var sellable := maxf(0.0, row.free - row.protected - row.handoff)
    result.merge({"registered": true, "circulating": true, "sale_quantity": sellable,
        "purchase_limit": floori(sellable), "all_stock_limit": floori(total(row)),
        "all_protected_limit": 0})
    return result


# Claims share a phase, physical address and purpose. Technology and demand
# stay in their existing systems; this ledger only allocates quantities.
var _allowances := {}
var _spare := {}
var _planned_free := {}
var activity := {}
var observe := false
var error := ""


static func claim(stage: int, city: String, pid: String, purpose: String, amount: float) -> Dictionary:
    return {"stage": stage, "city": city, "pid": pid, "purpose": purpose, "qty": amount}


func _group(claims: Array, stage: int) -> Dictionary:
    var grouped := {}
    for item in claims:
        if item.stage < stage or item.qty == 0.0:
            continue
        if not quantity(item.qty) or not rows.has(item.city) or not eligible(item.city, item.pid, item.purpose):
            error = "invalid purpose claim: %s/%s/%s" % [item.city, item.pid, item.purpose]
            return {}
        if not rows[item.city].has(item.pid):
            continue
        var phases: Dictionary = grouped.get_or_add(item.city, {}).get_or_add(item.pid, {})
        var purposes: Dictionary = phases.get_or_add(item.stage, {})
        purposes[item.purpose] = purposes.get(item.purpose, 0.0) + item.qty
    return grouped


# Take from assigned stock in phase order before apportioning any unassigned stock.
static func _net(phases: Dictionary, assigned: Dictionary) -> Dictionary:
    var remaining := assigned.duplicate()
    var result := {}
    var stages := phases.keys()
    stages.sort()
    for stage in stages:
        result[stage] = {}
        for purpose in phases[stage]:
            var desired: float = phases[stage][purpose]
            var owned := minf(desired, remaining.get(purpose, 0.0))
            remaining[purpose] = remaining.get(purpose, 0.0) - owned
            result[stage][purpose] = {"assigned": owned, "need": desired - owned}
    return result


static func _split(needs: Dictionary, order: String, supply: float) -> Dictionary:
    var amounts := {}
    for rank in order:
        var total := 0.0
        for purpose in needs:
            if category(purpose) == rank:
                total += needs[purpose]
        if total <= 0.0:
            continue
        var allocated := minf(supply, total)
        for purpose in needs:
            if category(purpose) == rank:
                amounts[purpose] = needs[purpose] * (allocated / total)
        supply -= allocated
    return {"amounts": amounts, "remaining": supply}


func allocate(claims: Array, stage: int) -> bool:
    _allowances = {}
    _spare = {}
    _planned_free = {}
    var grouped := _group(claims, stage)
    if not error.is_empty():
        return false
    for city in grouped:
        for pid in grouped[city]:
            var row: Dictionary = rows[city][pid]
            var phases := _net(grouped[city][pid], row.assigned)
            var totals := {}
            for later in phases:
                for purpose in phases[later]:
                    totals[purpose] = totals.get(purpose, 0.0) + phases[later][purpose].need
            var free := _split(totals, priority[pid], row.free - row.handoff)
            _spare.get_or_add(city, {})[pid] = free.remaining
            var current: Dictionary = _allowances.get_or_add(city, {}).get_or_add(pid, {})
            for purpose in phases.get(stage, {}):
                var plan: Dictionary = phases[stage][purpose]
                var free_granted := minf(plan.need, free.amounts.get(purpose, 0.0))
                _planned_free.get_or_add(city, {}).get_or_add(pid, {})[purpose] = free_granted
                current[purpose] = plan.assigned + free_granted
                if observe:
                    var detail := _activity(city, pid, purpose)
                    detail.requested += plan.assigned + plan.need
                    detail.temporary += free_granted
                    detail.unallocated += maxf(0.0, plan.need - free_granted)
    return true


func available(city: String, pid: String, purpose: String, include_spare: bool = false) -> float:
    if not eligible(city, pid, purpose):
        return 0.0
    var row: Dictionary = rows.get(city, {}).get(pid, {})
    if row.is_empty():
        return 0.0
    var limit: float = _allowances.get(city, {}).get(pid, {}).get(purpose, 0.0)
    if include_spare:
        var assigned: float = row.assigned.get(purpose, 0.0)
        var granted: float = _planned_free.get(city, {}).get(pid, {}).get(purpose, 0.0)
        limit = assigned + granted + _spare.get(city, {}).get(pid, row.free - row.handoff)
    return limit


func use(city: String, pid: String, purpose: String, amount: float, day: int, include_spare: bool = false) -> bool:
    if amount == 0.0:
        return true
    if not quantity(amount) or amount > available(city, pid, purpose, include_spare) + EPSILON:
        error = "purpose debit exceeds allocation: %s/%s/%s" % [city, pid, purpose]
        return false
    var row: Dictionary = rows[city][pid]
    var limit: Dictionary = _allowances.get_or_add(city, {}).get_or_add(pid, {})
    var allowed: float = limit.get(purpose, 0.0)
    var assigned := minf(amount, row.assigned.get(purpose, 0.0))
    var unassigned := minf(row.free - row.handoff, amount - assigned)
    if assigned > 0.0:
        row.assigned[purpose] -= assigned
        row.last_used[purpose] = day
    row.free -= unassigned
    limit[purpose] = maxf(0.0, allowed - amount)
    var grants: Dictionary = _planned_free.get_or_add(city, {}).get_or_add(pid, {})
    var granted: float = grants.get(purpose, 0.0)
    grants[purpose] = maxf(0.0, granted - unassigned)
    if include_spare:
        var spare: Dictionary = _spare.get_or_add(city, {})
        spare[pid] = maxf(0.0, spare.get(pid, row.free + unassigned - row.handoff) - maxf(0.0, unassigned - granted))
    if observe:
        var detail := _activity(city, pid, purpose)
        detail.assigned_used += assigned
        detail.free_used += unassigned
        detail.temporary_used += minf(unassigned, granted)
    return true


func produce(output: Dictionary) -> bool:
    for city in output:
        for pid in output[city]:
            var amount: float = output[city][pid]
            if amount == 0.0:
                continue
            if not quantity(amount) or not rows.get(city, {}).has(pid):
                error = "purpose output outside physical markets: %s/%s" % [city, pid]
                return false
            rows[city][pid].free += amount
    return true


func _activity(city: String, pid: String, purpose: String) -> Dictionary:
    return activity.get_or_add(city, {}).get_or_add(pid, {}).get_or_add(purpose, {
        "requested": 0.0, "temporary": 0.0, "unallocated": 0.0, "assigned_used": 0.0, "free_used": 0.0, "temporary_used": 0.0})


# Stock available at the start must cover the peak of the cumulative shortfall.
# At stage 2, conservative base output can serve that or later phases only.
func protect(claims: Array, supply: Dictionary, detail: bool = false, only := "") -> Dictionary:
    var grouped := _group(claims, 0)
    var report := {}
    for city in rows:
        if only != "" and city != only:
            continue
        for pid in rows[city]:
            var row: Dictionary = rows[city][pid]
            var phases := _net(grouped.get(city, {}).get(pid, {}), row.assigned)
            var opening := 0.0
            var required := 0.0
            var demand := 0.0
            var own := 0.0
            var carry := 0.0
            var lower: float = supply.get(city, {}).get(pid, 0.0)
            var timeline := []
            var deficits := []
            var allocation := {}
            var remaining: float = row.free - row.handoff
            for stage in range(5):
                if stage == 2:
                    carry += lower
                var needs := {}
                if not phases.has(stage):
                    if detail:
                        timeline.append(required)
                        deficits.append(0.0)
                    continue
                var net_demand := 0.0
                for purpose in phases[stage]:
                    var item: Dictionary = phases[stage][purpose]
                    demand += item.assigned + item.need
                    own += item.assigned
                    opening += item.need
                    net_demand += item.need
                    needs[purpose] = item.need
                var funded := _split(needs, priority[pid], carry)
                carry = funded.remaining
                for purpose in needs:
                    needs[purpose] = maxf(0.0, needs[purpose] - funded.amounts.get(purpose, 0.0))
                    required += needs[purpose]
                var split := _split(needs, priority[pid], remaining)
                remaining = split.remaining
                for purpose in split.amounts:
                    var granted: float = split.amounts[purpose]
                    if granted > 0.0:
                        allocation[purpose] = allocation.get(purpose, 0.0) + granted
                if detail:
                    timeline.append(required)
                    deficits.append(net_demand)
            row.protected = clampf(row.free - row.handoff - remaining, 0.0, row.free - row.handoff)
            if detail and (demand > 0.0 or lower > 0.0):
                report.get_or_add(city, {})[pid] = {"demand": demand, "assigned": own,
                    "base_floor": lower, "without_supply": opening, "required": required,
                    "prefix": timeline, "net_by_stage": deficits, "by_purpose": allocation,
                    "unprotected": maxf(0.0, required - row.protected)}
    return report

func observed_balances() -> Dictionary:
    var result := {}
    for city in rows:
        result[city] = {}
        for pid in rows[city]:
            result[city][pid] = view(city, pid)
    return result


func observed_activity() -> Dictionary:
    var result := activity.duplicate(true)
    for city in result:
        for pid in result[city]:
            for row in result[city][pid].values():
                row["released"] = maxf(0.0, row.temporary - row.temporary_used)
                row["unmet"] = maxf(0.0, row.requested - row.assigned_used - row.free_used)
    return result
