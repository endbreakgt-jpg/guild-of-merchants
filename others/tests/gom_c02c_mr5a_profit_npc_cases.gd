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
    print(test, " OK ", randi())
    scene.free()
    quit()
