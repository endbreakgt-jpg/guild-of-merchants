extends RefCounted
## Player information only. The pending snapshot is never returned before delivery.

var _visits := {}
var _pending := {}
var _received := {}
var _captured_day := -1


func _observe(w, city: String) -> Dictionary:
    var rows := {}
    for pid in w.stock[city]:
        rows[pid] = {
            "qty": w.stock[city][pid].qty, "mid": w.get_mid_price(city, pid),
            "bid": w.get_bid_price(city, pid), "ask": w.get_ask_price(city, pid)
        }
    return {"observed_day": w.day, "rows": rows}


func visit(w) -> void:
    if not w.player.enroute:
        _visits[w.player.city] = _observe(w, w.player.city)


func completed_day(w) -> void:
    # Use the regular seven-day report boundary. Capture the completed market,
    # then make only the preceding observation available to the player.
    if w.day == _captured_day or (w.day - 1) % 7 != 0:
        return
    _captured_day = w.day
    _received = _pending
    for record in _received.values():
        record.received_day = w.day
    _pending = {}
    for city in w.cities:
        _pending[city] = _observe(w, city)


func market(w, city: String) -> Dictionary:
    if not w.cities.has(city):
        return {"status": "unknown_city"}
    if city == w.player.city and not w.player.enroute:
        var live := _observe(w, city)
        return live.merged({"status": "known", "source": "local", "received_day": w.day, "age": 0})
    var report: Dictionary = _received.get(city, {})
    var seen: Dictionary = _visits.get(city, {})
    var take_visit: bool = not seen.is_empty() and (report.is_empty() or seen.observed_day >= report.observed_day)
    var record: Dictionary = seen if take_visit else report
    if record.is_empty():
        return {"status": "first_report_pending" if _captured_day >= 0 else "unobserved"}
    var result := record.duplicate(true)
    return result.merged({"status": "known", "source": "visit" if take_visit else "weekly",
        "received_day": record.get("received_day", record.observed_day), "age": w.day - record.observed_day})
