extends SceneTree

const Scene = preload("res://scenes/mr4_sandbox.tscn")
var scene
var m
var w
var notifications := 0

func _initialize():
    run.call_deferred()

func run():
    var test := OS.get_cmdline_user_args()[0]
    if test == "A01":
        var bare := World.new()
        assert(not bare.select_mr4_sandbox(root).ok)
        bare.free()
        for mode in ["bad", "off"]:
            scene = Scene.instantiate()
            scene.competition = mode
            root.add_child(scene)
            if mode == "bad":
                assert(scene.market == null and scene.startup_error != "")
            else:
                assert(scene.world.traders.is_empty() and scene.market.valid_funds(scene.world._market_trial_funds()))
            scene.free()
    scene = Scene.instantiate()
    scene.competition = "profit_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    scene.competition = "off"
    assert(m.ready() and m.competing and scene.competition == "profit_v1")
    assert(w.day == 119 and w.traders.size() == 3 and w.cities.size() == 24)
    assert(not w.save_to_slot(1) and w.make_market_trial_checkpoint().is_empty())
    for npc in w.traders:
        assert(npc.cash == 200 and npc.cap == 30 and npc.city == m.HOMES[npc.id])
    assert(m.valid_funds(w._market_trial_funds()))
    if test == "A02":
        common()
    print(test, " OK ", randi())
    scene.free()
    quit()


func common():
    var npc = w.traders[0]
    npc.city = "RE0001"
    var key := "RE0001/free/PR001/sell"
    var q = m.quote(key, 2)
    w.world_updated.connect(func():
        notifications += 1
        assert(not m.ready()))
    assert(m._quote_for("NPC02", key, 1).is_empty())
    m.active_id = "NPC02"
    var n = m._quote_for(npc.id, key, 2)
    assert(n.price == q.price and n.limit == 3 and not m._trade_for(npc.id, q))
    for bad in [0, -1, 1.2, NAN, 31]:
        assert(m._quote_for(npc.id, key, bad).is_empty())
    for fault in ["goods", "finance", "register", "forecast", "commit"]:
        assert(not m._trade_for(npc.id, n, fault) and m.serial == 0 and npc.cash == 200)
    assert(m._trade_for(npc.id, n) and npc.cash == 180 and m.used(npc.id) == 16)
    assert(m._quote_for(npc.id, key, 1).remaining == q.remaining - 2)
    assert(not m._trade_for(npc.id, n) and m.log_rows.is_empty())
    var trip = m._move_for(npc.id, "RE0002")
    assert(trip.total == m.route("RE0001", "RE0002", 16).total)
    assert(not m._depart_for(npc.id, trip, "commit") and m._depart_for(npc.id, trip))
    assert(m._quote_for(npc.id, key, 1).is_empty() and not m._depart_for(npc.id, trip))
    m.active_id = ""
    assert(not m.trade(q) and notifications == 0)
    assert(m.trade(m.quote(key, 1)) and notifications == 1)
    assert(m.valid_funds(w._market_trial_funds()))
