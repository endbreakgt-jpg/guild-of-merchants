extends SceneTree

const SANDBOX = preload("res://scenes/d3a_sandbox.tscn")


func _initialize() -> void:
    call_deferred("_run")


func _game() -> Node:
    var scene := SANDBOX.instantiate()
    root.add_child(scene)
    return scene


func _run() -> void:
    var scene = _game()
    var w: World = scene.world
    assert(w != null)
    var initial := w.make_market_trial_checkpoint_json()
    var first := w.d3a_quote_move("RE0003")
    assert(first.ok and first.days == 1 and first.breakdown.toll == 1)
    assert(w.make_market_trial_checkpoint_json() == initial)
    assert(not w.d3a_quote_move("RE0024").ok)
    assert(not w.step_land_trial_day(120).ok)
    w.step_one_turn()
    assert(w.day == 119 and w.turn == 1 and not w.d3a_depart(first).ok)
    w.step_one_turn()
    assert(w.day == 120 and w.turn == 0)
    var arrival := []
    w.player_arrived.connect(func(cid): arrival.append([w.day, cid, w._land.phase]))
    for dest in ["RE0002", "RE0004"]:
        var quote := w.d3a_quote_move(dest)
        var cash: float = w.player.cash
        var private_before: float = w.city_private[dest]
        var public_before: float = w.cities[dest].funds
        assert(w.d3a_depart(quote).ok and not w.d3a_depart(quote).ok)
        assert(not w.player_buy("PR001", 1))
        assert(is_equal_approx(cash - w.player.cash, quote.need))
        assert(is_equal_approx(w.city_private[dest] - private_before, quote.breakdown.travel))
        assert(is_equal_approx(w.cities[dest].funds - public_before, quote.breakdown.tax + quote.breakdown.toll))
        for elapsed in range(quote.days):
            assert(w.player.enroute)
            assert(w.d3a_step_day().ok)
        assert(not w.player.enroute and w.player.city == dest and w.player.last_arrival_day == w.day)
        assert(absf(w.LandTrial.total(w.LandTrial.funds(w)) - 94700.0) < 0.000001)
    assert(arrival == [[122, "RE0002", "complete"], [123, "RE0004", "complete"]])
    # A deliberately positioned fixture exercises the far-side three-day road.
    w.player.city = "RE0018"
    w.player.cargo["PR001"] = 2
    var loaded := w.d3a_quote_move("RE0019")
    assert(loaded.ok and loaded.days == 3 and loaded.breakdown.tax > 0 and loaded.used == 16)
    w._land.block_settlement_for_fixture = true
    assert(not w.d3a_depart(loaded).ok and not w.player.enroute)
    w._land.block_settlement_for_fixture = false
    assert(w.d3a_depart(loaded).ok)
    for elapsed in range(3):
        assert(w.d3a_step_day().ok)
    assert(w.player.city == "RE0019" and w.player.cargo.PR001 == 2)
    w.city_private.RE0019 += w.player.cash
    w.player.cash = 0.0
    assert(not w.d3a_quote_move("RE0018").ok)
    var day_before := w.day
    assert(not w.d3a_step_day("off", "land_after_core").ok and w.day == day_before + 1)
    assert(not w.d3a_step_day().ok and w.day == day_before + 1 and not w.d3a_stop_reason().is_empty())
    scene.free()
    print("A-02 turn/day, 1/2/3-day routes, settlement, stale/retry and arrival sequence OK")
    quit()
