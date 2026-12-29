extends SceneTree

func _initialize():
    run.call_deferred()

func check(scene):
    var book = scene.ledger
    var unsold := 0.0
    for lots in scene.market.lots.values():
        unsold += book.cost(lots)
    assert(is_equal_approx(book.profit(), scene.world.player.cash - 500 + unsold))
    assert(book.revision == scene.market.revision)

func run():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    root.add_child(scene)
    var ui = scene.get_node("SandboxView")
    var m = scene.market
    var book = scene.ledger
    var guide = ui._guide
    var buy = m.quote(guide.BUY, 2)
    assert(not m.trade(buy, "finance") and guide.step == 1 and book.revision == 0)
    assert(m.trade(buy) and not m.trade(buy))
    check(scene)
    assert(m.depart(m.move_quote("RE0002")))
    check(scene)
    for i in 2:
        assert(m.advance().ok)
    assert(book.lines[3].contains("到着"))
    var sale = m.quote(guide.SALE, 1)
    assert(m.trade(sale) and guide.step == 4 and guide.sold == 1)
    check(scene)
    assert(book.sold_cost == 10 and book.purchases == 20 and book.tax == sale.tax)
    ui._refresh()
    ui._refresh()
    scene.world.world_updated.emit()
    assert(book.lines.size() == 5 and guide.step == 4)
    assert(m.trade(m.quote(guide.SALE, 1)) and guide.step == 5)
    check(scene)
    assert(is_equal_approx(book.profit(), 0.013333333333))
    assert(m.depart(m.move_quote("RE0001")) and guide.step == 6)
    check(scene)
    var profit = book.profit()
    for number in range(8, 212):
        book.record(number, {"day": number + 120, "arrived": false}, scene.world)
    assert(book.lines.size() == 200 and book.profit() == profit and book.purchases == 20)
    print("ledger OK ", profit)
    scene.free()
    quit()
