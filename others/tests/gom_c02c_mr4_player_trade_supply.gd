extends SceneTree

var m
var w: World


func _initialize():
    call_deferred("test")


# Isolated fixture only. Each created cargo lot is part of the test opening.
func fixture(city: String, pid: String, qty: int) -> void:
    w.player.city = city
    w.player.cargo[pid] = qty
    m.lots[pid] = [{"city": city, "quantity": qty, "cost": 2.0, "day": w.day}]


func test():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    root.add_child(scene)
    m = scene.market
    w = scene.world
    var ui = scene.get_node("SandboxView")
    var samples := []
    var local := []
    var full := []
    for day in range(120, 128):
        if OS.get_cmdline_user_args().has("A02"):
            assert(m.advance().ok)
            continue
        var key := "RE0001/free/PR001/sell"
        var t := Time.get_ticks_usec()
        for i in range(20):
            assert(not m.quote(key, 1).is_empty())
        samples.append(Time.get_ticks_usec() - t)
        var q: Dictionary = m.quote(key, 1)
        var a: Dictionary = m._goods(q)
        var b: Dictionary = m._goods(q)
        t = Time.get_ticks_usec()
        assert(m._replan(a, q))
        local.append(Time.get_ticks_usec() - t)
        t = Time.get_ticks_usec()
        assert(m._replan(b, q, true))
        full.append(Time.get_ticks_usec() - t)
        for field in ["book", "offers", "external", "changes", "price", "stock"]:
            assert(a[field] == b[field], field)
        assert(a.scans == 1 and b.scans == 24)
        assert(m.advance().ok)
    print("8 dates usec quotes20/local/full ", samples, local, full)
    assert(m.intel.market(w, "RE0003").age == 7)
    fixture("RE0001", "PR015", 1)
    var key := "RE0001/household/PR015/buy"
    var q: Dictionary = m.quote(key, 1)
    assert(not q.registered and q.limit == 1)
    assert(not m.trade(q, "register") and not w.stock.RE0001.has("PR015"))
    assert(m.trade(q) and w.stock.RE0001.PR015.qty == 1 and w.get_market_trial_price_history("RE0001", "PR015").size() == 1)
    assert(w.get_market_purpose_stock("RE0001", "PR015").assigned.household == 1)
    assert(w.get_market_external_stock("RE0001", "PR015").purchase_limit == 0)
    fixture("RE0003", "PR016", 1)
    key = "RE0003/public/PR016/buy"
    q = m.quote(key, 1)
    var funds = w.cities.RE0003.funds
    w.cities.RE0003.funds = q.gross - q.tax * 0.5
    assert(m.quote(key, 1).limit == 0 and not m.trade(q))
    w.cities.RE0003.funds = funds
    ui._select_city("RE0003")
    ui._direction.current_tab = 1
    ui._refresh()
    ui._select_product(key)
    assert(not ui._confirm.disabled and ui._quote_details.text.contains("手取"))
    var previous_tax = scene.ledger.tax
    var previous_gross = scene.ledger.gross
    ui._trade()
    while ui._busy:
        await process_frame
    assert(is_equal_approx(w.cities.RE0003.funds, funds - q.gross + q.tax))
    assert(is_equal_approx(scene.ledger.tax - previous_tax, q.tax))
    assert(is_equal_approx(scene.ledger.gross - previous_gross, q.gross))
    print("A02 public/registration OK")
    if OS.get_cmdline_user_args().has("A02"):
        scene.free()
        quit()
        return
    fixture("RE0003", "PR017", 3)
    var bread := "RE0003/household/PR017/buy"
    var bq = m.quote(bread, 3)
    assert(bq.remaining == 10 and m.trade(bq) and m.core._purpose_book.open[bread].open_qty == 7)
    fixture("RE0003", "PR003", 3)
    key = "RE0003/industry:RE0003:MILL/PR003/buy"
    var flour := "RE0003/industry:RE0003:BAKE/PR083/buy"
    var initial = m.core._purpose_book.open[flour].open_qty
    q = m.quote(key, 3)
    var before = m.core.prepare(w.day + 1, w.stock, w.price, w._market_trial_funds(), {}, false, "", null, true)
    assert(before.ok and m.trade(q))
    var residual = m.core._purpose_book.open.get(flour, {}).get("open_qty", 0)
    print("wheat ", q.remaining, " -> ", m.core._purpose_book.open[key].open_qty, " flour ", initial, " -> ", residual)
    print(m.log_rows.back().changes)
    assert(residual < initial and m.core._purpose_book.open[key].open_qty == q.remaining - 3)
    var after = m.advance(false, "", true)
    assert(after.ok)
    print("flour output ", before.report.flows.RE0003.PR083.processing_output, " -> ", after.flows.RE0003.PR083.processing_output)
    assert(after.flows.RE0003.PR083.processing_output > before.report.flows.RE0003.PR083.processing_output)
    assert(w.get_market_trial_price_history("RE0001", "PR015").size() == 2)
    var now := w.day
    assert(m.advance(false, "orders").is_empty() and w.day == now and not m.ready())
    print("A03 supply OK")
    scene.free()
    quit()
