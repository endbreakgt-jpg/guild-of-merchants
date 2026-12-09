extends RefCounted

const Finance = preload("res://scripts/finance_system.gd")
const Procurement = preload("res://scripts/player_procurement_contract.gd")
const MODES := ["off", "procurement_v1"]
const SCHEMA := 1
const MAX_ID := 9007199254740991
const ACTIVE_LIMIT := 3

var _handlers := {}
var _entries := {}
var _active := {}
var _boards := {}
var _next_id := 1
var _last_day := -1
var events: Array = []


func configure(w) -> void:
    var procurement := Procurement.new()
    procurement.configure(w)
    _handlers[Procurement.KIND] = procurement


func snapshot() -> Dictionary:
    return {"schema": SCHEMA, "next_id": _next_id, "last_day": _last_day,
        "entries": _entries.duplicate(true)}


func _view(entry: Dictionary) -> Dictionary:
    var view := entry.duplicate(true)
    view.payload = _handlers[entry.kind].display(entry)
    view.erase("key")
    return view


func board(city: String) -> Array:
    var result := []
    for id in _boards.get(city, []):
        if _entries[id].status == "OFFERED":
            result.append(_view(_entries[id]))
    return result


func event(kind: String, entry: Dictionary, day: int, fields: Dictionary = {}) -> void:
    events.append({"event": kind, "day": day, "id": entry.id, "kind": entry.kind,
        "contract": _view(entry)}.merged(fields))


func update_boards(w) -> void:
    if w.day <= _last_day:
        return
    var incoming: Dictionary = w._classified_incoming_cargo()
    var rows: Dictionary = w._orders.snapshot().orders
    var keys := rows.keys()
    keys.sort()
    var orders := []
    for key in keys:
        if rows[key].order_type == "buy":
            orders.append(rows[key])
    for city in w.cities:
        var ids: Array = _boards.get_or_add(city, [])
        var occupied := {}
        var kept := []
        for id in ids:
            var entry: Dictionary = _entries[id]
            if entry.status != "OFFERED":
                continue
            if _handlers[entry.kind].valid(w, entry, incoming):
                kept.append(id)
                occupied[entry.key] = true
                continue
            entry.status = "EXPIRED_OFFER" if w.day > entry.offer_until else "WITHDRAWN"
            entry.resolved_day = w.day
            event("withdraw", entry, w.day)
        var rank: int = w._contracts_city_rank(city)
        var open_slots := clampi(2 + floori(float(rank) / 3.0), 3, 5) - kept.size()
        for handler in _handlers.values():
            for offer in handler.candidates(w, city, incoming, orders, occupied, open_slots):
                if _next_id >= MAX_ID:
                    break
                var id := _next_id
                _next_id += 1
                offer.merge({"id": id, "status": "OFFERED", "created_day": w.day, "posted_day": w.day,
                    "accepted_day": null, "resolved_day": null, "escrow": [],
                    "credit_success": 1, "credit_failure": -1, "credit_applied": 0.0})
                _entries[id] = offer
                kept.append(id)
                occupied[offer.key] = true
                open_slots -= 1
        _boards[city] = kept
    _last_day = w.day


func active_and_history() -> Array:
    var result := []
    for entry in _entries.values():
        if entry.accepted_day != null:
            result.append(_view(entry))
    return result


func _ref(id: int) -> Array:
    return ["escrow", "player_contract:%d" % id, "reward"]


func _is_offer(id: int) -> bool:
    return _entries.has(id) and _entries[id].status == "OFFERED"


func escrow_binding(ref: Array, staged: Dictionary) -> Array:
    var id := str(ref[1]).trim_prefix("player_contract:").to_int()
    if ref != _ref(id):
        return []
    if _active.has(id):
        return [_active[id], "reserved_reward"]
    var pending: Dictionary = staged.get("player_contract", {})
    if pending.get("id") == id and pending.get("reserved_reward") == 0.0 and _is_offer(id):
        return [pending, "reserved_reward"]
    return []


func escrow_exists(ref: Array, opening: Array) -> bool:
    var pending := {"id": str(ref[1]).trim_prefix("player_contract:").to_int(), "reserved_reward": 0.0}
    return not escrow_binding(ref, {"player_contract": pending} if ref == opening else {}).is_empty()


func balances(out: Dictionary) -> void:
    for id in _active:
        out[_ref(id)] = _active[id].reserved_reward


func include_reservations(incoming: Dictionary, dated: bool) -> void:
    for entry in _active.values():
        var reservation: Dictionary = entry.reservation
        if reservation.is_empty():
            continue
        var city: Dictionary = incoming.get_or_add(reservation.dst, {})
        var row: Dictionary = city.get_or_add(reservation.product, {"confirmed": 0, "provisional": 0})
        row.confirmed += reservation.qty
        if dated:
            row.unknown = row.get("unknown", 0) + reservation.qty


func quote_accept(w, id: Variant) -> Dictionary:
    if not id is int or not _is_offer(id) or _entries[id].board_city != w.player.city:
        return _failure("この都市で有効な募集を選んでください")
    if _active.size() >= ACTIVE_LIMIT:
        return _failure("同時に受諾できる契約は3件です")
    var entry: Dictionary = _entries[id]
    if not _handlers.has(entry.kind):
        return _failure("未対応の契約種別です")
    var reservation: Dictionary = _handlers[entry.kind].prepare_accept(w, entry, w._classified_incoming_cargo())
    if reservation.is_empty():
        return _failure("募集の需要・供給・期限・予算を満たしません")
    var ref := _ref(id)
    var pending := {"id": id, "reserved_reward": 0.0}
    var legs := [Finance.leg(entry.payer_account, ref, entry.reward.gross, "player_contract_reserve")]
    if not Finance.quote(w, legs, {"player_contract": pending}).ok:
        return _failure("報酬を確保できません")
    return {"ok": true, "id": id, "day": w.day, "turn": w.turn, "revision": w._d3a_action_revision,
        "contract": _view(entry), "reservation": reservation,
        "warnings": _handlers[entry.kind].accept_warnings(w, entry)}


func accept(w, id: Variant, quote: Dictionary) -> Dictionary:
    var current := quote_accept(w, id)
    if not current.ok:
        return current
    if current != quote:
        return _failure("見積が古くなりました。募集を選び直してください")
    var entry: Dictionary = _entries[id]
    var ref := _ref(id)
    var pending := {"id": id, "reserved_reward": 0.0}
    var legs := [Finance.leg(entry.payer_account, ref, entry.reward.gross, "player_contract_reserve")]
    if not w._settle_player_contract(legs, {"player_contract": pending}):
        return _failure("報酬を確保できません")
    var reservation: Dictionary = current.reservation
    # Handler validated the live order and quantity in this synchronous operation.
    if not reservation.is_empty():
        w._orders.allocate(reservation.dst, reservation.product, "buy", reservation.qty)
    entry.status = "ACTIVE"
    entry.accepted_day = w.day
    entry.escrow = ref
    entry.reserved_reward = pending.reserved_reward
    entry.reservation = reservation.duplicate(true)
    _active[id] = entry
    event("accept", entry, w.day, {"legs": legs})
    return {"ok": true, "contract": _view(entry), "legs": legs}


func _failure(reason: String) -> Dictionary:
    return {"ok": false, "error": reason}
