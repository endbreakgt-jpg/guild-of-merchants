extends SceneTree
const Scene = preload("res://scenes/mr4_sandbox.tscn")
const Policy = preload("res://scripts/mr5b_policy.gd")
var m
var w


func _initialize():
    run.call_deferred()


func run():
    var scene = Scene.instantiate()
    scene.competition = "carrier_v1"
    scene.render = false
    root.add_child(scene)
    m = scene.market
    w = scene.world
    assert(m.ready() and w.traders.size() == 9 and m.valid_funds(w._market_trial_funds()))
    assert(not w.save_to_slot(1) and not w.restore_market_trial_checkpoint({}).ok)
    var expected := ["01020304050607/08","060809101224/02111323","131415161718192021/111222",
        "1516171819202122/131423","10121321222324/0911141520","09101112131415222324/081621"]
    var coverage := {}
    for id in m.areas:
        var area: Dictionary = m.areas[id]
        var core := ""
        var outer := ""
        var cities := area.keys()
        cities.sort()
        for c in cities:
            if area[c] < 3:
                core += c.right(2)
                coverage[c] = coverage.get(c, 0) + 1
            else:
                outer += c.right(2)
            for d in w.adj[c]:
                assert(m.route(c, d, 0, id).is_empty() != Policy.allowed(area, c, d))
        assert(core + "/" + outer == expected.pop_front())
        m.active_id = id
        assert(m._quote_for(id,"RE0001/free/PR001/sell",1).is_empty())
    m.active_id = ""
    assert(coverage.size() == 24 and coverage.values().count(1) == 8)
    assert(Policy.terms(1, 1, 1, 2, 3).is_empty())
    assert(Policy.terms(5, 1, 1, 2, 3).origin == "buy")
    assert(Policy.terms(2, 1, 1, 5, 5).origin == "sell")
    assert(Policy.terms(2, 1, 1, 5, 10, 20, 10).origin == "buy")
    assert(Policy.terms(2, 1, 1, 5, 10, 10, 10).origin == "sell")
    assert(Policy.terms(2, 1, 1, 5, 5, 10, 0).is_empty())
    w.player.key_items = {"toll_pass_pilton": 2, "guild_permit_father": 1}
    assert(m.route("RE0001", "RE0002", 16, "NPC01").tax_mult == 1.0)
    m._actor("NPC01").key_items = w.player.key_items.duplicate()
    assert(m.route("RE0001", "RE0002", 16, "NPC01").tax_mult == 0.9)
    assert(m.route("RE0001", "RE0002", 31, "NPC01").is_empty())
    print("coverage ", coverage)
    scene.free()
    print("OK ", randi())
    quit()
