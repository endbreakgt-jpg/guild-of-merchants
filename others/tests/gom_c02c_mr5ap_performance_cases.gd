extends "res://others/tests/gom_c02c_mr4_player_trade_supply.gd"
## Compare every changed city against the uncached all-city path.
var calls := 0


func caps() -> void:
    for c in m.core._purpose.rows:
        for p in m.core._purpose.rows[c]:
            var row: Dictionary = m.core._purpose.rows[c][p]
            var total: float = m.core._external.protection[c].get(p, row.protected)
            assert(total >= row.protected and total <= row.free - row.handoff + 1e-9)
            var limit := floori(maxf(0, row.free - total - row.handoff))
            assert(w.get_market_external_stock(c, p).purchase_limit == limit)
            var key: String = c + "/free/" + p + "/sell"
            assert(m.core._purpose_book.open.get(key, {}).get("open_qty", 0) <= limit)


func compare(key: String) -> void:
    var quote: Dictionary = m.quote(key, 1)
    assert(quote.limit >= 1)
    var a: Dictionary = m._goods(quote)
    var b: Dictionary = m._goods(quote)
    assert(m._replan(a, quote))
    var frozen: Dictionary = m._day_inputs.duplicate(true)
    assert(m._replan(b, quote, true))
    for field in ["stock", "price", "book", "offers", "external", "changes", "closed", "cargo", "lots", "consumed"]:
        assert(a[field] == b[field], field)
    assert(a.purpose.rows == b.purpose.rows)
    assert(a.deferred[quote.city] == b.deferred[quote.city])
    assert(a.scans == 1 and b.scans == 24)
    var before := calls
    var serial: int = m.serial
    for fault in ["forecast", "commit"]:
        assert(not m.trade(quote, fault))
        assert(calls == before and serial == m.serial and quote == m.quote(key, 1))
    assert(m.trade(quote) and calls == before + 1)
    assert(frozen == m._day_inputs and m.core._purpose_book == b.book)
    assert(m.core._external == b.external and m.core._purpose.rows == b.purpose.rows)
    caps()


func test():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    root.add_child(scene)
    w = scene.world
    m = scene.market
    w.world_updated.connect(func():
        calls += 1
        assert(not m.ready() and m.advance().is_empty()))
    var key := "RE0001/free/PR001/sell"
    compare(key)
    compare(key)
    var other = load("res://scenes/mr4_sandbox.tscn").instantiate()
    root.add_child(other)
    assert(other.market._day_inputs.is_empty())
    assert(other.market.quote(key, 1).remaining == m.quote(key, 1).remaining + 2)
    other.free()
    var first: Dictionary = m._day_inputs
    for i in 8:
        assert(m.advance().ok and not is_same(first, m._day_inputs))
        caps()
    fixture("RE0001", "PR015", 1)
    compare("RE0001/household/PR015/buy")
    fixture("RE0003", "PR016", 1)
    compare("RE0003/public/PR016/buy")
    var day := w.day
    var started := 0
    for i in 7:
        started += 1
        if not m.advance(false, "forecast").get("ok", false):
            break
    assert(started == 1 and w.day == day and m._day_inputs.is_empty() and not m.ready())
    print("cache/caps OK ", calls, " ", randi())
    scene.free()
    quit()
