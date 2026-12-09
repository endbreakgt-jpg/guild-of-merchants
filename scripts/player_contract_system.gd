extends RefCounted

const Procurement = preload("res://scripts/player_procurement_contract.gd")
const MODES := ["off", "procurement_v1"]
const SCHEMA := 1
const MAX_ID := 9007199254740991
const ACTIVE_LIMIT := 3

var _handlers := {}
var _entries := {}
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
