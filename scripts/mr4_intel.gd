extends "res://scripts/d3a_market_intel.gd"
## Snapshot only public terms. Balances and production never enter the report.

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
    return {"observed_day": w.day, "rows": rows, "registered": w.stock[city].keys()}


func market(w, city: String) -> Dictionary:
    var record := super.market(w, city)
    if record.get("age", 0) >= 14:
        return {"status": "expired", "observed_day": record.observed_day, "received_day": record.received_day,
            "age": record.age}
    return record
