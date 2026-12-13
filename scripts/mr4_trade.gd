extends RefCounted
## Session for the dedicated MR4 owner. World remains the physical ledger.
const Finance = preload("res://scripts/finance_system.gd")
const Roads = preload("res://scripts/regional_price_routes.gd")
const Demand = preload("res://scripts/purpose_order_demand.gd")
const Book = preload("res://scripts/purpose_order_book.gd")
var w: World
var core
var roads := Roads.new()
var lots := {}
var revision := 0
var busy := false
var stopped := ""
var log_rows := []


func start(world: World) -> bool:
    if w != null or world._mr4_owner == null or world.get_parent() != world._mr4_owner \
            or not world._mr4_scene(world._mr4_owner) or world._market_trial == null:
        return false
    w = world
    core = w._market_trial
    var cfg: Dictionary = core._regional_settings
    return roads.configure(cfg.cities, cfg.roads, cfg.costs) and valid_funds(w._market_trial_funds())


func valid_funds(f: Dictionary) -> bool:
    var total: float = f.player
    if not f.treasury.is_empty() or not is_finite(total) or total < 0:
        return false
    for account in [f.public, f.private]:
        if account.size() != w.cities.size():
            return false
        for city in w.cities:
            if not account.has(city) or not is_finite(account[city]) or account[city] < 0:
                return false
            total += account[city]
    return absf(total - 92900) < 0.000001


func ready() -> bool:
    return is_instance_valid(w) and w._mr4_owner != null and w.get_parent() == w._mr4_owner \
        and w._mr4_owner.market == self and w._market_trial == core and w.turn == 0 \
        and w._market_trial_modes_valid() and w.day == core._purpose_book.day and stopped.is_empty() and not busy


func used() -> int:
    var n := 0
    for p in w.player.cargo:
        n += w.products[p].size * w.player.cargo[p]
    return n


func stamp() -> Dictionary:
    return {"session": get_instance_id(), "day": w.day, "turn": w.turn, "revision": revision,
        "city": w.player.city, "cash": w.player.cash, "cap": w.player.cap, "used": used(),
        "cargo": w.player.cargo.duplicate(), "enroute": w.player.enroute}


func quote(key: String, qty: Variant) -> Dictionary:
    if not ready() or w.player.enroute or not qty is int or qty <= 0 or qty > w.player.cap:
        return {}
    var order: Dictionary = core._purpose_book.open.get(key, {})
    var offer: Dictionary = core._regional_offers.get(key, {})
    if order.is_empty() or offer.is_empty() or order.city != w.player.city or order.updated != w.day \
            or offer.order_id != order.id or offer.day != w.day or offer.quantity != order.open_qty \
            or not order.side in ["sell", "buy"] or not w.products.has(order.pid) \
            or key != Book.key(order.city, order.purpose, order.pid, order.side):
        return {}
    var c: String = order.city
    var p: String = order.pid
    var purchase: bool = order.side == "sell"
    var size: int = w.products[p].size
    var price: float = offer.price
    if price <= 0 or not is_finite(price) or size < 1:
        return {}
    var limit: int = order.open_qty
    var payer := Finance.actor(w.player, true) if purchase else Demand.account(c, order.purpose)
    var balance: float = w.player.cash
    if purchase:
        var view := w.get_market_external_stock(c, p)
        if not view.registered or order.purpose != "free" or order.payer != Finance.private_account(c):
            return {}
        limit = mini(limit, mini(view.purchase_limit, floori(float(w.player.cap - used()) / size)))
    else:
        if order.payer != payer or not core._purpose.eligible(c, p, order.purpose):
            return {}
        balance = w.cities[c].funds if order.purpose == "public" else w.city_private[c]
        limit = mini(limit, w.player.cargo.get(p, 0))
    limit = mini(limit, floori(balance / price))
    var gross: float = qty * price
    var tax := 0.0 if purchase else gross * roads.sale_tax(c)
    var result := stamp()
    result.merge({"key": key, "id": order.id, "side": order.side, "pid": p, "purpose": order.purpose,
        "payer": payer, "balance": balance, "quantity": qty, "limit": limit, "price": price, "size": size,
        "gross": gross, "tax": tax, "remaining": order.open_qty, "registered": w.stock[c].has(p)})
    return result


func _goods(q: Dictionary) -> Dictionary:
    var c: String = q.city
    var p: String = q.pid
    var purchase: bool = q.side == "sell"
    var delta: int = q.quantity if purchase else -q.quantity
    var stock := w.stock.duplicate(true)
    var prices := w.price.duplicate(true)
    var purpose = core._purpose.fork()
    var cargo: Dictionary = w.player.cargo.duplicate()
    var origin := lots.duplicate(true)
    var consumed := []
    var legs := []
    var actor := Finance.actor(w.player, true)
    if not q.registered:
        if purchase:
            return {}
        stock[c][p] = core._market_fields(c, p)
        stock[c][p].qty = 0.0
        prices[c][p] = core._regional_reference[c][p]
        purpose.rows[c][p] = {"free": 0.0, "assigned": {}, "last_used": {}, "protected": 0.0, "handoff": 0.0}
    var row: Dictionary = purpose.rows[c][p]
    stock[c][p].qty -= delta
    cargo[p] = cargo.get(p, 0) + delta
    if purchase:
        row.free -= delta
        origin.get_or_add(p, []).append({"city": c, "quantity": delta, "cost": q.price, "day": w.day})
        legs.append(Finance.leg(actor, Finance.private_account(c), q.gross, "mr4_purchase"))
    else:
        row.assigned[q.purpose] = row.assigned.get(q.purpose, 0.0) - delta
        var left: int = q.quantity
        while left > 0:
            if origin.get(p, []).is_empty():
                return {}
            var lot: Dictionary = origin[p][0]
            var n := mini(left, lot.quantity)
            consumed.append(lot.merged({"quantity": n}, true))
            lot.quantity -= n
            left -= n
            if lot.quantity == 0:
                origin[p].pop_front()
        if cargo[p] == 0:
            cargo.erase(p)
            origin.erase(p)
        legs.append(Finance.leg(q.payer, actor, q.gross - q.tax, "mr4_wholesale"))
        legs.append(Finance.leg(q.payer, Finance.public_account(c), q.tax, "mr4_tax"))
    var settlement := Finance._prepare_settlement(w, legs, {}, false, false, true)
    if not settlement.ok or not valid_funds(w._market_trial_funds()):
        return {}
    var quantities := {}
    for city in stock:
        quantities[city] = {}
        for pid in stock[city]:
            quantities[city][pid] = stock[city][pid].qty
    if not purpose.valid(quantities) or prices != core._regional.market_references(stock):
        return {}
    return {"stock": stock, "price": prices, "purpose": purpose, "cargo": cargo, "lots": origin,
        "writes": settlement.writes, "consumed": consumed}


func _settle(writes: Array) -> void:
    for entry in writes:
        entry[0][entry[1]] = entry[2]
    # Keep the fixed validator strict between authorized operations.
    core._fixed_funds = w._market_trial_funds().duplicate(true)


func _publish(event: Dictionary) -> void:
    revision += 1
    log_rows.append(event.duplicate(true))
    if log_rows.size() > 200:
        log_rows.pop_front()
    w.world_updated.emit()
    busy = false


func trade(q: Dictionary, fault := "") -> bool:
    if not q.get("key") is String or q != quote(q.key, q.get("quantity")) or q.quantity > q.limit:
        return false
    if not core._validate_market(w.stock, w.price, w._market_trial_funds()).ok:
        return false
    var next := _goods(q)
    if next.is_empty() or fault in ["goods", "finance", "register"]:
        return false
    if not _replan(next, q) or not fault.is_empty():
        return false
    busy = true
    if not q.registered:
        core._markets[q.city][q.pid] = core._market_fields(q.city, q.pid)
        core._registered_since.get_or_add(q.city, {})[q.pid] = w.day
    w.stock = next.stock
    w.price = next.price
    w.player.cargo = next.cargo
    lots = next.lots
    core._purpose = next.purpose
    core._purpose_book = next.book
    core._regional_offers = next.offers
    core._external = next.external
    _settle(next.writes)
    _publish(q.merged({"fifo": next.consumed, "changes": next.changes, "scans": next.scans, "days": next.days}))
    return true


func _replan(_next: Dictionary, _q: Dictionary) -> bool:
    # Fail closed until the same-day projection is installed.
    return false
