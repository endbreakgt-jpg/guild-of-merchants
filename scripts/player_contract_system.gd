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
var _origins := {}
var _boards := {}
var _next_id := 1
var _last_day := -1
var events: Array = []
var _event_day := -1


func configure(w) -> void:
    var procurement := Procurement.new()
    procurement.configure(w)
    _handlers[Procurement.KIND] = procurement


func snapshot() -> Dictionary:
    return {"schema": SCHEMA, "next_id": _next_id, "last_day": _last_day,
        "entries": _entries.duplicate(true), "origins": _origins.duplicate(true)}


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
    if day != _event_day:
        _event_day = day
        while not events.is_empty() and events[0].day < day - 1:
            events.pop_front()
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
            # Unaccepted offers are retained in the recent events only. The ID is never reused.
            _entries.erase(id)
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
                event("post", offer, w.day)
                kept.append(id)
                occupied[offer.key] = true
                open_slots -= 1
        _boards[city] = kept
    _last_day = w.day


func active_and_history(w) -> Array:
    var result := []
    for entry in _entries.values():
        if entry.accepted_day != null:
            result.append(view_with_eligibility(w, entry))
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
    var plan: Dictionary = _handlers[entry.kind].prepare_accept(w, entry, w._classified_incoming_cargo())
    if not plan.get("ok", false):
        return _failure("募集の需要・供給・期限・予算を満たしません")
    var ref := _ref(id)
    var pending := {"id": id, "reserved_reward": 0.0}
    var legs := [Finance.leg(entry.payer_account, ref, entry.reward.gross, "player_contract_reserve")]
    if not Finance.quote(w, legs, {"player_contract": pending}).ok:
        return _failure("報酬を確保できません")
    return {"ok": true, "id": id, "day": w.day, "turn": w.turn, "revision": w._d3a_action_revision,
        "contract": _view(entry), "reservation": plan.get("reservation", {}),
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


func _origins_match(w, pid: String) -> bool:
    var row: Dictionary = _origins.get(pid, {})
    var total := 0
    for city in row:
        if not w.cities.has(city) or not row[city] is int or row[city] <= 0:
            return false
        total += row[city]
    return total == w.player.cargo.get(pid, 0)


func eligible_cargo(w, pid: String, excluded: String) -> int:
    if not _origins_match(w, pid):
        return 0
    return int(w.player.cargo.get(pid, 0)) - int(_origins.get(pid, {}).get(excluded, 0))


func purchase_cargo(w, pid: String, qty: int, city: String) -> Dictionary:
    if not _origins_match(w, pid):
        return {}
    var row: Dictionary = _origins.get(pid, {}).duplicate()
    row[city] = row.get(city, 0) + qty
    return {"row": row}


func remove_cargo(w, pid: String, qty: int, excluded: String = "") -> Dictionary:
    if eligible_cargo(w, pid, excluded) < qty:
        return {}
    var row: Dictionary = _origins[pid].duplicate()
    var cities := row.keys()
    cities.sort()
    var left := qty
    var consumed := {}
    for city in cities:
        if city == excluded:
            continue
        var count := mini(left, row[city])
        if count <= 0:
            break
        left -= count
        consumed[city] = count
        row[city] -= count
        if row[city] == 0:
            row.erase(city)
    return {"row": row, "consumed": consumed}


func commit_origins(pid: String, plan: Dictionary) -> void:
    if plan.row.is_empty():
        _origins.erase(pid)
    else:
        _origins[pid] = plan.row


func _resolution(w, entry: Dictionary, status: String) -> Dictionary:
    var plan: Dictionary = _handlers[entry.kind].prepare_resolution(w, entry, status, self)
    if not plan.get("ok", false):
        return {}
    var paid: float = entry.reserved_reward
    if paid != entry.reward.gross or not is_finite(paid) or paid <= 0.0 or entry.escrow != _ref(entry.id):
        return {}
    var to: Array = Finance.actor(w.player, true) if status == "DONE" else entry.payer_account
    var reason := {"DONE": "deliver", "CANCELLED": "cancel", "EXPIRED": "expire"}
    return {"status": status, "event": reason[status], "plan": plan, "legs": [Finance.leg(entry.escrow, to, paid,
        "player_contract_" + reason[status])]}


func _commit_resolution(w, entry: Dictionary, receipt: Dictionary) -> Dictionary:
    var plan: Dictionary = receipt.plan
    _handlers[entry.kind].apply_resolution(w, plan, self)
    receipt.erase("plan")
    if plan.has("transfer"):
        receipt["transfer"] = plan.transfer
    var province: String = entry.issuer_province
    var previous: float = w.get_province_reputation(province)
    var wanted: float = entry.credit_success if receipt.status == "DONE" else entry.credit_failure
    var current := clampf(previous + wanted, 0.0, 100.0)
    w.rep_by_province[province] = current
    entry.credit_applied = current - previous
    entry.status = receipt.status
    entry.resolved_day = w.day
    var reservation: Dictionary = entry.reservation
    entry.reservation = {}
    _active.erase(entry.id)
    receipt.merge({"id": entry.id, "province": province, "old_credit": previous, "credit": current,
        "credit_delta": entry.credit_applied, "released": reservation})
    event(receipt.event, entry, w.day, receipt)
    return receipt


func expire(w) -> Dictionary:
    var legs := []
    var receipts := {}
    for id in _active:
        var entry: Dictionary = _active[id]
        if w.day <= entry.deadline:
            continue
        var receipt := _resolution(w, entry, "EXPIRED")
        if receipt.is_empty():
            return _failure("契約期限処理の確保金に不整合があります")
        receipts[id] = receipt
        legs.append_array(receipt.legs)
    if not legs.is_empty() and not w._settle_player_contract(legs):
        return _failure("契約期限処理の返金が成立しません")
    var resolved := []
    for id in receipts:
        resolved.append(_commit_resolution(w, _active[id], receipts[id]))
    return {"ok": true, "receipts": resolved}


func deliver_at_arrival(w) -> Array:
    var resolved := []
    var ids := _active.keys()
    ids.sort()
    for id in ids:
        var entry: Dictionary = _active[id]
        var receipt := _resolution(w, entry, "DONE")
        if receipt.is_empty():
            continue
        if not w._settle_player_contract(receipt.legs):
            event("reject", entry, w.day, {"reason": "delivery_settlement"})
            continue
        resolved.append(_commit_resolution(w, entry, receipt))
    return resolved


func quote_cancel(w, id: Variant) -> Dictionary:
    if not id is int or not _active.has(id):
        return _failure("受諾中の契約を選んでください")
    var entry: Dictionary = _active[id]
    var receipt := _resolution(w, entry, "CANCELLED")
    if receipt.is_empty() or not Finance.quote(w, receipt.legs).ok:
        return _failure("契約の報酬を返金できません")
    return {"ok": true, "id": id, "day": w.day, "turn": w.turn, "city": w.player.city,
        "revision": w._d3a_action_revision, "contract": _view(entry)}


func cancel(w, id: Variant, quote: Dictionary) -> Dictionary:
    var current := quote_cancel(w, id)
    if not current.ok:
        return current
    if current != quote:
        return _failure("契約の状態が変わりました。取消条件を確認し直してください")
    var entry: Dictionary = _active[id]
    var receipt := _resolution(w, entry, "CANCELLED")
    if not w._settle_player_contract(receipt.legs):
        return _failure("契約の報酬を返金できません")
    return {"ok": true, "receipt": _commit_resolution(w, entry, receipt)}


func view_with_eligibility(w, entry: Dictionary) -> Dictionary:
    var view := _view(entry)
    view.eligible_qty = _handlers[entry.kind].eligible(w, entry, self)
    return view


func sale_shortfalls(w, pid: String, qty: int) -> PackedStringArray:
    var affected := PackedStringArray()
    var plan := remove_cargo(w, pid, qty)
    if plan.is_empty():
        return affected
    for entry in _active.values():
        if _handlers[entry.kind].sale_shortfall(w, entry, pid, plan, self):
            affected.append(str(entry.id))
    return affected
