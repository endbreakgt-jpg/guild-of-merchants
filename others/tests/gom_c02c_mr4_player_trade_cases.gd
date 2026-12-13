extends SceneTree


func _initialize():
    call_deferred("test")


func test():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    root.add_child(scene)
    var m = scene.market
    var w: World = scene.world
    assert(m.ready() and w.day == 119 and w.products.size() == 82)
    assert(w.make_market_trial_checkpoint().is_empty() and not w.save_to_slot(1))
    assert(not w.prepare_market_trial_day(120).ok and not w.player_buy("PR001", 1))
    var key := "RE0001/free/PR001/sell"
    var q: Dictionary = m.quote(key, 1)
    assert(q.limit >= 1)
    for invalid in [0, -1, 1.0, NAN, 500]:
        assert(m.quote(key, invalid).is_empty())
    var goods: Dictionary = m._goods(q)
    assert(goods.cargo.PR001 == 1 and goods.stock.RE0001.PR001.qty == w.stock.RE0001.PR001.qty - 1)
    assert(w.player.cargo.is_empty() and w.player.cash == 500)
    print("MR4 OK")
    scene.free()
    quit()
