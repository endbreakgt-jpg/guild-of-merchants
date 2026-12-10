extends RefCounted
## MR-1 partitions the existing physical balance. Reservations are bounds on free stock.

const MODE := "purpose_stock_v1"
const PRIORITY_PATH := "res://data/economy_v1/mr/purpose_priority.csv"
const HORSE := "PR081"
const EPSILON := 0.000000001
const CROSS_CITY := ["household", "business", "public"]

var priority := {}
var placements := {}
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


func initialize(catalog: Dictionary, quantities: Dictionary, source: String) -> bool:
    priority = read_priority(source, catalog.products)
    if priority.is_empty():
        return false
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
        if not placements.has(id) or placements[id] != city:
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
            var total: float = row.free
            for purpose in row.assigned:
                if not purpose is String or not eligible(city, pid, purpose) or not quantity(row.assigned[purpose]):
                    return false
                total += row.assigned[purpose]
            for purpose in row.last_used:
                var day: Variant = row.last_used[purpose]
                if not purpose is String or not eligible(city, pid, purpose) or not quantity(day) or floor(day) != day:
                    return false
            if not quantity(total) or absf(total - quantities[city][pid]) > EPSILON:
                return false
    return true


func view(city: String, pid: String) -> Dictionary:
    var row: Dictionary = rows.get(city, {}).get(pid, {})
    if row.is_empty():
        return {"registered": false, "circulating": priority.has(pid)}
    var result := row.duplicate(true)
    var sellable := maxf(0.0, row.free - row.protected - row.handoff)
    result.merge({"registered": true, "circulating": true, "sale_quantity": sellable,
        "purchase_limit": floori(sellable)})
    return result
