extends RefCounted

const Finance = preload("res://scripts/finance_system.gd")
const MODES := ["off", "observe_v1", "purchase_v1", "dual_v1", "mixed_v1"]
const DISPATCH_MODES := ["purchase_v1", "dual_v1", "mixed_v1"]
const EMPTY := {"orders": {}, "next_id": 1, "last_day": -1}
const HEADER := "day,event,id,city,product,side,desired,created,registered,reasons,local_power,adjacent_qty,remote_qty,partners,route_blocks,capacity_blocks,funds_blocks,margin_blocks,conflict"
var _book := EMPTY.duplicate(true)

func snapshot() -> Dictionary:
    return _book.duplicate(true)

func restore(book: Dictionary) -> void:
    _book = book.duplicate(true)

func open_order(city: String, pid: String, side: String) -> Dictionary:
    return _book.orders.get("%s/%s/%s" % [city, pid, side], {}).duplicate(true)

# Called only after successful escrow reservation; no validation or IO here.
func allocate(city: String, pid: String, side: String, quantity: int) -> int:
    var key := "%s/%s/%s" % [city, pid, side]
    var order: Dictionary = _book.orders.get(key, {})
    if order.is_empty():
        return 0
    var assigned := mini(order.open_qty, quantity)
    order.open_qty -= assigned
    order["allocated_today"] = order.get("allocated_today", 0) + assigned
    if order.open_qty == 0:
        _book.orders.erase(key)
    return assigned

func evaluate(w, forecast: Dictionary = {}) -> void:
    if _book.last_day == w.day:
        return
    var incoming: Dictionary = w._classified_incoming_cargo()
    var month: int = w.get_calendar().month
    var next_id: int = _book.next_id
    var fresh := {}
    var sells := {}
    var budgets := {}
    for city in w.cities:
        budgets[city] = Finance.available(w, Finance.private_account(city))
        var industry: Dictionary = w._city_industry_demand(city) if forecast.is_empty() else {}
        var arrivals: Dictionary = incoming.get(city, {})
        var keys: Dictionary = forecast[city] if not forecast.is_empty() else w.stock[city].duplicate()
        if forecast.is_empty():
            keys.merge(industry)
            keys.merge(w._demand.city_overrides.get(city, {}))
        var products := keys.keys()
        products.sort()
        for pid in products:
            var basis: Dictionary = forecast[city][pid] if not forecast.is_empty() else w._logistics_demand_snapshot(city, pid, industry.get(pid, {}), arrivals.get(pid, {}), month)
            if not _representable(basis.additional_need) or not _representable(basis.exportable_surplus):
                push_error("Order quantity outside exact save range: %s/%s" % [city, pid])
                return
            var buy := int(basis.get("buy_qty", floori(basis.additional_need)))
            var sell := floori(basis.exportable_surplus)
            var explicit_living: bool = w._demand.city_overrides.get(city, {}).has(pid) and basis.household_daily_average > 0
            if not basis.registered and ((forecast.is_empty() and not explicit_living and basis.industry_max_input <= 0) or (not forecast.is_empty() and basis.P <= 0 and not basis.has("comparison"))):
                continue
            if buy < 1 and (sell < 1 or not basis.registered):
                continue
            var side := "buy" if buy > 0 else "sell"
            var qty := buy if buy > 0 else sell
            var key := "%s/%s/%s" % [city, pid, side]
            var previous: Dictionary = _book.orders.get(key, {})
            if previous.is_empty() and next_id >= 9007199254740991:
                push_error("Order ID space exhausted")
                return
            var reasons := []
            if side == "sell":
                reasons.append("surplus")
            else:
                if basis.household_daily_average > 0:
                    reasons.append("household")
                if basis.industry_max_input > 0:
                    reasons.append("industry")
                if basis.replenishment_target > basis.net_requirement or reasons.is_empty():
                    reasons.append("commercial")
            var price: float = w.get_mid_price(city, pid)
            var order := {"order_id": previous.get("order_id", next_id), "order_type": side,
                "issuer_type": "city_commerce", "issuer_id": city, "city_id": city,
                "payer_account": Finance.private_account(city), "product_id": pid,
                "desired_qty": qty, "open_qty": qty, "confirmed_qty": 0, "reasons": reasons,
                "reference_price": price, "created_day": previous.get("created_day", w.day),
                "updated_day": w.day, "state": "OPEN", "basis": basis,
                "conflict": buy > 0 and sell > 0, "local_power": Finance.affordable_quantity(
                    budgets[city], 0, price, qty) if side == "buy" else 0,
                "adjacent_qty": 0, "remote_qty": 0, "partners": 0, "route_blocks": 0,
                "capacity_blocks": 0, "funds_blocks": 0, "margin_blocks": 0}
            if previous.is_empty():
                next_id += 1
            fresh[key] = order
            if side == "sell":
                if not sells.has(pid):
                    sells[pid] = []
                sells[pid].append(order)
    var lanes := {}
    for buyer in fresh.values():
        if buyer.order_type == "buy" and (buyer.basis.registered or not forecast.is_empty()):
            for seller in sells.get(buyer.product_id, []):
                _quote(w, buyer, seller, budgets, lanes)
    if not forecast.is_empty():
        for key in _book.orders:
            if not fresh.has(key):
                w._land.event("order_cancel", {"order": _book.orders[key]})
        for key in fresh:
            var action := "order_issue"
            if _book.orders.has(key):
                action = "order_shrink" if fresh[key].desired_qty < _book.orders[key].desired_qty else "order_update"
            w._land.event(action, {"order": fresh[key]})
    if w._trace.active:
        for key in _book.orders:
            if not fresh.has(key):
                _event(w, "CANCELLED", _book.orders[key])
        for key in fresh:
            var event := "issued"
            if _book.orders.has(key):
                event = "shrunk" if fresh[key].desired_qty < _book.orders[key].desired_qty else "updated"
            _event(w, event, fresh[key])
            if w.order_mode in DISPATCH_MODES and fresh[key].order_type == "buy":
                var order: Dictionary = fresh[key]
                w._trace.observe_purchase_open(w.day, order.city_id, order.product_id, order.desired_qty)
    _book.next_id = next_id
    _book.orders = fresh
    _book.last_day = w.day

static func _representable(amount: float) -> bool:
    return is_finite(amount) and amount >= 0 and amount < 9007199254740992.0

func _quote(w, buyer: Dictionary, seller: Dictionary, budgets: Dictionary, lanes: Dictionary) -> void:
    var src: String = seller.city_id
    var dst: String = buyer.city_id
    var key := src + "/" + dst
    if not lanes.has(key):
        var adjacent: bool = dst in w.adj.get(src, [])
        var days := 0
        var capacity := 0
        if adjacent:
            days = maxi(1, w._route_days(src, dst))
            for trader in w.traders:
                if trader.role == "logistics" and w._carrier_route_allowed(trader, src, dst):
                    capacity = maxi(capacity, trader.cap)
        else:
            if not lanes.has(src):
                lanes[src] = _travel_days(w, src)
            days = lanes[src].get(dst, 0)
        lanes[key] = [adjacent, days, capacity]
    var lane: Array = lanes[key]
    var size := maxi(1, w.products[buyer.product_id].size)
    var qty := mini(buyer.open_qty, seller.open_qty)
    for order in [buyer, seller]:
        order.partners += 1
    if lane[1] == 0:
        buyer.route_blocks += 1
        seller.route_blocks += 1
        return
    if lane[0]:
        qty = mini(qty, floori(float(lane[2]) / size))
        if qty == 0:
            buyer.capacity_blocks += 1
            seller.capacity_blocks += 1
            return
    var price: float = seller.reference_price
    var fixed: float = w.logistics_reward_base
    var variable: float = w.logistics_reward_per_cap_day * size * lane[1]
    var buy_qty := Finance.affordable_quantity(budgets[dst], fixed, price + variable, qty)
    var sell_qty := mini(Finance.affordable_quantity(budgets[dst], 0, price, qty),
        Finance.affordable_quantity(budgets[src], fixed, variable, qty))
    if buy_qty == 0:
        buyer.funds_blocks += 1
    if sell_qty == 0:
        seller.funds_blocks += 1
    elif sell_qty * price <= fixed + sell_qty * variable:
        seller.margin_blocks += 1
        sell_qty = 0
    var field := "adjacent_qty" if lane[0] else "remote_qty"
    buyer[field] = maxi(buyer[field], buy_qty)
    seller[field] = maxi(seller[field], sell_qty)

# Positive route durations. Compute one distance map per origin per evaluation.
func _travel_days(w, src: String) -> Dictionary:
    var distances := {src: 0}
    var pending := [src]
    while not pending.is_empty():
        var nearest := 0
        for i in range(1, pending.size()):
            if distances[pending[i]] < distances[pending[nearest]]:
                nearest = i
        var city: String = pending.pop_at(nearest)
        for neighbor in w.adj.get(city, []):
            var days: int = distances[city] + w._route_days(city, neighbor)
            if not distances.has(neighbor) or days < distances[neighbor]:
                distances[neighbor] = days
                if neighbor not in pending:
                    pending.append(neighbor)
    return distances

func _event(w, event: String, o: Dictionary) -> void:
    w._trace.row("orders_daily", [w.day, event, o.order_id, o.city_id, o.product_id, o.order_type,
        o.desired_qty, o.created_day, int(o.basis.registered), "+".join(o.reasons), o.local_power,
        o.adjacent_qty, o.remote_qty, o.partners, o.route_blocks, o.capacity_blocks,
        o.funds_blocks, o.margin_blocks, int(o.conflict)])

static func valid(mode: Variant, book: Variant, day: int, master, reader, dated_forecast: Dictionary = {}) -> bool:
    if mode not in MODES or not book is Dictionary or not book.get("orders") is Dictionary:
        return false
    if not reader.integer(book.get("last_day"), -1) or book.last_day > day:
        return false
    if not reader.integer(book.get("next_id"), 1):
        return false
    if mode == "off" or book.last_day == -1:
        return book.orders.is_empty()
    var ids := {}
    var pairs := {}
    for key in book.orders:
        var o: Variant = book.orders[key]
        if not o is Dictionary or o.get("order_type") not in ["buy", "sell"] or o.get("state") != "OPEN":
            return false
        if not master.city_ranks.has(o.get("city_id")) or not master.products.has(o.get("product_id")):
            return false
        var pair := "%s/%s" % [o.city_id, o.product_id]
        if key != pair + "/" + str(o.order_type) or pairs.has(pair):
            return false
        if not reader.integer(o.get("order_id"), 1) or o.order_id >= book.next_id or ids.has(o.order_id):
            return false
        ids[o.order_id] = true
        pairs[pair] = true
        var allocated: Variant = o.get("allocated_today", 0)
        if not reader.integer(o.get("desired_qty"), 1) or not reader.integer(o.get("open_qty"), 1) or o.get("confirmed_qty") != 0:
            return false
        if not reader.integer(allocated, 0) or o.open_qty + allocated != o.desired_qty:
            return false
        if not reader.number(o.get("reference_price")) or o.reference_price < 0:
            return false
        if not reader.integer(o.get("created_day"), 0) or o.created_day > book.last_day or o.get("updated_day") != book.last_day:
            return false
        if o.get("issuer_type") != "city_commerce" or o.get("issuer_id") != o.city_id or o.get("payer_account") != Finance.private_account(o.city_id):
            return false
        if not o.get("reasons") is Array or o.reasons.is_empty() or not o.get("basis") is Dictionary:
            return false
        if not o.basis.get("registered") is bool or not o.get("conflict") is bool:
            return false
        for field in ["stock", "replenishment_target", "source_protection_target", "incoming_confirmed",
                "incoming_provisional", "additional_need", "exportable_surplus", "household_daily_average", "industry_max_input"]:
            if not reader.number(o.basis.get(field)) or o.basis[field] < 0:
                return false
        var expected: float = o.basis.additional_need if o.order_type == "buy" else o.basis.exportable_surplus
        if not dated_forecast.is_empty():
            var forecast: Dictionary = dated_forecast[o.city_id][o.product_id]
            if o.basis != forecast:
                return false
            if o.order_type == "buy":
                expected = forecast.buy_qty
        if floor(expected) != o.desired_qty or (o.order_type == "sell" and not o.basis.registered):
            return false
        for reason in o.reasons:
            if reason not in ["household", "industry", "commercial", "surplus"]:
                return false
        for field in ["local_power", "adjacent_qty", "remote_qty", "partners", "route_blocks", "capacity_blocks", "funds_blocks", "margin_blocks"]:
            if not reader.integer(o.get(field), 0):
                return false
        if max(o.local_power, o.adjacent_qty, o.remote_qty) > o.desired_qty:
            return false
    return true
