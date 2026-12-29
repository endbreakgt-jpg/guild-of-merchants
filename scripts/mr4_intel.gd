extends "res://scripts/d3a_market_intel.gd"
## Snapshot only public terms. Balances and production never enter the report.

var show_issued := false


func _observe(w, city: String) -> Dictionary:
    var rows := {}
    var book: Dictionary = w._market_trial._purpose_book.open
    for key in book:
        var row: Dictionary = book[key]
        if row.city != city:
            continue
        var quote: Dictionary = w._market_trial._regional_offers[key]
        rows[key] = {"id": row.id, "pid": row.pid, "side": row.side, "purpose": row.purpose,
            "qty": row.open_qty, "price": quote.price, "reference": quote.reference,
            "registered": w.stock[city].has(row.pid)}
        if show_issued:
            rows[key]["issued"] = row.issued
    return {"observed_day": w.day, "rows": rows, "registered": w.stock[city].keys()}


func market(w, city: String) -> Dictionary:
    var record := super.market(w, city)
    if record.get("age", 0) >= 14:
        return {"status": "expired", "observed_day": record.observed_day, "received_day": record.received_day,
            "age": record.age}
    return record


# Only the observation layer sees the market. The policy receives detached rows.
func context(w: World, actor: Dictionary) -> Dictionary:
    return {"day": w.day, "player": actor, "cities": w.cities, "stock": w.stock,
        "_market_trial": w._market_trial}


func known(w: World, actor: Dictionary, city: String) -> Dictionary:
    var record := market(context(w, actor), city)
    return {"source": record.get("source", "unknown"), "observed": record.get("observed_day"),
        "received": record.get("received_day"), "rows": record.get("rows", {}).duplicate(true),
        "visited": _visits.get(city, {}).get("observed_day", 0)}


func history() -> Array:
    return [_visits, _pending, _received, _captured_day]
