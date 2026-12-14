extends RefCounted
## The isolated economy only calls evaluate. Reservation/transfer candidates
## describe the contract for a future joint goods-and-funded-settlement commit.

const Demand = preload("res://scripts/purpose_order_demand.gd")
const Forecast = preload("res://scripts/purpose_order_forecast.gd")
const Stock = preload("res://scripts/purpose_stock.gd")


static func key(city: String, purpose: String, pid: String, side: String) -> String:
    return "%s/%s/%s/%s" % [city, purpose, pid, side]


static func empty(day: int) -> Dictionary:
    return {"day": day, "next_order": 1, "next_reservation": 1, "open": {}, "reservations": {}}


static func evaluate(previous: Dictionary, day: int, intents: Dictionary) -> Dictionary:
    if day != previous.day + 1:
        return {}
    var result := empty(day)
    result.next_order = previous.next_order
    result.next_reservation = previous.next_reservation
    var reserved := {}
    for id in previous.reservations:
        var receipt: Dictionary = previous.reservations[id]
        if receipt.state == "reserved":
            result.reservations[id] = receipt.duplicate(true)
            if receipt.has("buy_id") and previous.open.get(receipt.key, {}).get("id") != receipt.buy_id:
                continue
            reserved[receipt.key] = reserved.get(receipt.key, 0) + receipt.remaining
    var events := []
    var keys := intents.keys()
    keys.sort()
    for address in keys:
        var intent: Dictionary = intents[address]
        if intent.open_qty == 0:
            continue
        var prior: Dictionary = previous.open.get(address, {})
        var row := intent.duplicate(true)
        row.merge({"id": result.next_order if prior.is_empty() else prior.id,
            "issued": day if prior.is_empty() else prior.issued, "updated": day, "state": "open",
            "reserved": reserved.get(address, 0), "delivered": prior.get("delivered", 0)})
        var event := "update"
        if prior.is_empty():
            if result.next_order >= Forecast.MAX_QUANTITY:
                return {}
            result.next_order += 1
            event = "open"
        elif row.open_qty < prior.open_qty:
            event = "shrink"
        elif row.open_qty > prior.open_qty:
            event = "grow"
        result.open[address] = row
        events.append({"kind": event, "id": row.id, "key": address, "qty": row.open_qty, "issued": row.issued})
    var old_keys: Array = previous.open.keys()
    old_keys.sort()
    for address in old_keys:
        if result.open.has(address):
            continue
        var old: Dictionary = previous.open[address]
        var intent: Dictionary = intents.get(address, {})
        var reason: String = intent.get("reason", "demand_ended" if old.side == "buy" else "no_surplus")
        events.append({"kind": "close", "id": old.id, "key": address, "qty": 0, "issued": old.issued, "reason": reason})
    return {"book": result, "events": events}


static func reserve_candidate(book: Dictionary, address: String, source: String, quantity: int, eta: Variant,
    deadline: int, stock: Stock, roads: Forecast, capacity: int) -> Dictionary:
    var order: Dictionary = book.open.get(address, {})
    if order.is_empty() or order.side != "buy" or source == order.city or quantity <= 0 or quantity > order.open_qty:
        return {}
    if capacity <= 0 or quantity > capacity or not roads.distances.get(source, {}).has(order.city):
        return {}
    if not stock.eligible(order.city, order.pid, order.purpose) or deadline < book.day or deadline > Demand.MAX_DAY \
            or (eta != null and (not eta is int or eta < book.day or eta > deadline)):
        return {}
    var available := int(stock.view(source, order.pid).get("purchase_limit", 0))
    for old in book.reservations.values():
        if old.state == "reserved" and old.source == source and old.pid == order.pid:
            available -= old.remaining
    if quantity > available or book.next_reservation >= Forecast.MAX_QUANTITY:
        return {}
    var result := book.duplicate(true)
    var id := str(result.next_reservation)
    var row: Dictionary = result.open[address]
    result.reservations[id] = {"id": result.next_reservation, "key": address, "order_id": row.id, "city": row.city,
        "purpose": row.purpose, "pid": row.pid, "payer": row.payer, "source": source, "created": book.day,
        "eta": eta, "deadline": deadline, "quantity": quantity, "remaining": quantity, "delivered": 0,
        "released": 0, "state": "reserved"}
    result.next_reservation += 1
    row.open_qty -= quantity
    row.reserved += quantity
    if row.open_qty == 0:
        result.open.erase(address)
    return result


static func release_candidate(book: Dictionary, id: String, expiry: bool) -> Dictionary:
    var receipt: Dictionary = book.reservations.get(id, {})
    if receipt.get("state") != "reserved" or (expiry and book.day <= receipt.deadline):
        return {}
    var result := book.duplicate(true)
    var row: Dictionary = result.reservations[id]
    row.released = row.remaining
    row.remaining = 0
    row.state = "expired" if expiry else "cancelled"
    if result.open.has(row.key):
        result.open[row.key].reserved -= row.released
    return result


static func deliver_candidate(book: Dictionary, id: String, quantity: int, stock: Stock) -> Dictionary:
    var receipt: Dictionary = book.reservations.get(id, {})
    if receipt.get("state") != "reserved" or quantity <= 0 or quantity > receipt.remaining or book.day > receipt.deadline:
        return {}
    if not stock.eligible(receipt.city, receipt.pid, receipt.purpose) \
            or stock.view(receipt.source, receipt.pid).get("purchase_limit", 0) < quantity:
        return {}
    var result := book.duplicate(true)
    var ledger: Stock = stock.fork()
    var row: Dictionary = result.reservations[id]
    var newly_registered: bool = not ledger.rows[row.city].has(row.pid)
    if newly_registered:
        ledger.rows[row.city][row.pid] = {"free": 0.0, "assigned": {}, "last_used": {}, "protected": 0.0, "handoff": 0.0}
    var assigned: Dictionary = ledger.rows[row.city][row.pid].assigned
    assigned[row.purpose] = assigned.get(row.purpose, 0.0) + quantity
    ledger.rows[row.source][row.pid].free -= quantity
    row.delivered += quantity
    row.remaining -= quantity
    if row.remaining == 0:
        row.state = "fulfilled"
    if result.open.has(row.key):
        var order: Dictionary = result.open[row.key]
        order.reserved -= quantity
        if order.id == row.order_id:
            order.delivered += quantity
    return {"book": result, "stock": ledger, "registration_candidate": newly_registered}
