extends RefCounted

const Finance = preload("res://scripts/finance_system.gd")
const KIND := "procurement"
const SCHEMA := 1
const MAX_CAPACITY := 30

var _distances := {}


func configure(w) -> void:
    for city in w.cities:
        _distances[city] = w._orders._travel_days(w, city)


func remaining(w, city: String, pid: String, incoming: Dictionary) -> Dictionary:
    var order: Dictionary = w._orders.open_order(city, pid, "buy")
    if order.is_empty() or not w._land.forecast.get(city, {}).has(pid):
        return {}
    var basis: Dictionary = w._land.basis(w, city, pid, incoming)
    var qty := mini(order.open_qty, int(basis.get("buy_qty", basis.buy_floor)))
    return {"order_id": order.order_id, "qty": qty, "payer": order.payer_account} if qty > 0 else {}


func _source(w, board: String, dest: String, pid: String, minimum: int, days_left: int) -> Dictionary:
    var best := {}
    # Geography insertion order is not part of the tie break.
    for city in w.cities:
        if city == dest:
            continue
        var duration: int = _distances[city].get(dest, -1)
        var approach: int = _distances[board].get(city, -1)
        var stock: float = w.stock[city].get(pid, {}).get("qty", 0.0)
        var need_days := approach + duration + 2
        if duration <= 0 or approach < 0 or stock < minimum or need_days > days_left:
            continue
        if best.is_empty() or duration < best.days or (duration == best.days and city < best.city):
            best = {"city": city, "days": duration, "needed": need_days, "qty": floori(stock)}
    return best


func candidates(w, board: String, incoming: Dictionary, orders: Array, occupied: Dictionary, limit: int) -> Array:
    var result := []
    var province: String = w.get_city_province_id(board)
    if province.is_empty():
        return result
    for order in orders:
        if result.size() >= limit:
            break
        var dest: String = order.city_id
        var pid: String = order.product_id
        var key := dest + "/" + pid
        if occupied.has(key) or not order.order_type == "buy" or not w.products.has(pid):
            continue
        if dest == board or w.get_city_province_id(dest) != province or not _distances[board].has(dest):
            continue
        var need := remaining(w, dest, pid, incoming)
        if need.is_empty():
            continue
        var source := _source(w, board, dest, pid, 1, 20)
        if source.is_empty():
            continue
        var unit_size: int = w.products[pid].size
        var reward_unit: float = w.get_bid_price(dest, pid)
        var capacity := floori(float(MAX_CAPACITY) / unit_size)
        var ceiling := mini(mini(need.qty, source.qty), capacity)
        var funds := Finance.available(w, need.payer)
        var qty := Finance.affordable_quantity(funds, 3.0, reward_unit + 0.25 * unit_size * source.days, ceiling)
        if qty <= 0:
            continue
        var goods := reward_unit * qty
        var fee: float = 3.0 + 0.25 * qty * unit_size * source.days
        var deadline: int = w.day + maxi(8, source.needed)
        result.append({"kind": KIND, "schema": SCHEMA, "board_city": board, "issuer_province": province,
            "payer_account": need.payer, "offer_until": deadline, "deadline": deadline,
            "reward": {"goods": goods, "fee": fee, "gross": goods + fee, "tax": 0.0, "net": goods + fee},
            "references": {"order_id": need.order_id}, "key": key,
            "payload": {"dst": dest, "pid": pid, "qty": qty, "size": unit_size,
                "capacity": qty * unit_size, "bid": reward_unit, "transport_days": source.days,
                "needed_days": source.needed}})
    return result


func valid(w, offer: Dictionary, incoming: Dictionary) -> bool:
    if offer.schema != SCHEMA or w.day > offer.offer_until:
        return false
    var p: Dictionary = offer.payload
    if p.dst == offer.board_city:
        return false
    var need := remaining(w, p.dst, p.pid, incoming)
    if need.is_empty() or need.order_id != offer.references.order_id or need.payer != offer.payer_account:
        return false
    if need.qty < p.qty or Finance.available(w, need.payer) < offer.reward.gross:
        return false
    return not _source(w, offer.board_city, p.dst, p.pid, p.qty, offer.deadline - w.day).is_empty()


func display(offer: Dictionary) -> Dictionary:
    # Only published conditions. The selected supply city's identity and live conditions stay private.
    return offer.payload.duplicate(true)


func prepare_accept(w, offer: Dictionary, incoming: Dictionary) -> Dictionary:
    var p: Dictionary = offer.payload
    if not p.get("qty") is int or p.qty <= 0 or not w.products.has(p.get("pid")) or not w.cities.has(p.get("dst")):
        return {}
    if p.size != w.products[p.pid].size or p.capacity != p.qty * p.size or p.capacity > mini(MAX_CAPACITY, w.player.cap):
        return {}
    var reward: Dictionary = offer.reward
    if not is_finite(reward.gross) or reward.gross <= 0.0 or reward.tax != 0.0 or reward.net != reward.gross:
        return {}
    if reward.goods != p.bid * p.qty or reward.fee != 3.0 + 0.25 * p.capacity * p.transport_days \
            or reward.gross != reward.goods + reward.fee or not valid(w, offer, incoming):
        return {}
    return {"ok": true, "reservation": {"dst": p.dst, "product": p.pid, "qty": p.qty,
        "eta": null, "order_id": offer.references.order_id}}


func accept_warnings(w, offer: Dictionary) -> Array:
    var warnings := []
    if w._cargo_used(w.player) + offer.payload.capacity > w.player.cap:
        warnings.append("今の荷物と合わせると積載枠が不足します")
    if offer.reward.goods > w.player.cash:
        warnings.append("所持金が契約の商品対価を下回ります。実際の仕入額は市場次第です")
    return warnings


func prepare_resolution(w, offer: Dictionary, status: String, ledger) -> Dictionary:
    if status != "DONE":
        return {"ok": true}
    var p: Dictionary = offer.payload
    if p.dst != w.player.city or w.day > offer.deadline or not w._land_can_receive(p.dst, p.pid, p.qty):
        return {}
    var origins: Dictionary = ledger.remove_cargo(w, p.pid, p.qty, p.dst)
    if origins.is_empty():
        return {}
    return {"ok": true, "transfer": {"city": p.dst, "pid": p.pid, "qty": p.qty, "origins": origins}}


func apply_resolution(w, plan: Dictionary, ledger) -> void:
    var transfer: Dictionary = plan.get("transfer", {})
    if transfer.is_empty():
        return
    var pid: String = transfer.pid
    var city: String = transfer.city
    var qty: int = transfer.qty
    var left: int = w.player.cargo[pid] - qty
    if left > 0:
        w.player.cargo[pid] = left
    else:
        w.player.cargo.erase(pid)
    ledger.commit_origins(pid, transfer.origins)
    if w.stock[city].has(pid):
        w.stock[city][pid].qty += qty
    else:
        w._market_trial.register_market(city, pid, qty, w.stock, w.price)


func eligible(w, offer: Dictionary, ledger) -> int:
    return ledger.eligible_cargo(w, offer.payload.pid, offer.payload.dst)


func sale_shortfall(w, offer: Dictionary, pid: String, plan: Dictionary, ledger) -> bool:
    var p: Dictionary = offer.payload
    if p.pid != pid:
        return false
    var removed := 0
    for city in plan.consumed:
        if city != p.dst:
            removed += int(plan.consumed[city])
    return removed > 0 and eligible(w, offer, ledger) - removed < p.qty
