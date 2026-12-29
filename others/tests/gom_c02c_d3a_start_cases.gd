extends SceneTree

const SANDBOX = preload("res://scenes/d3a_sandbox.tscn")


func _initialize() -> void:
    call_deferred("_run")


func _run() -> void:
    var bare := World.new()
    assert(not bare.select_d3a_sandbox(root, "floor_v1").ok)
    assert(bare.economy_profile_status().profile == "legacy")
    var child := Node.new()
    bare.add_child(child)
    assert(not bare.select_economy_profile("economy_v1").ok)
    bare.free()
    for policy in ["floor_v1", "reorder_lot_v1"]:
        var scene = SANDBOX.instantiate()
        scene.order_policy = policy
        root.add_child(scene)
        var w: World = scene.world
        assert(w != null and scene.startup_error.is_empty(), scene.startup_error)
        assert(w.day == 119 and w.turn == 0 and w.player.city == "RE0001")
        assert(w.player.cash == 500.0 and w.player.cap == 40 and w.player.cargo.is_empty())
        assert(w.traders.size() == 9 and w.LandTrial.total(w.LandTrial.funds(w)) == 94700.0)
        assert(w._market_trial_options.order_quantity_policy == policy)
        assert(w.get_node_or_null("Story") == null and not w.select_economy_profile("legacy").ok)
        assert(not w.place_player_for_story("RE0002") and not w.debug_test_inventory_begin())
        assert(not w.save_to_slot(1) and not w.load_from_slot(1) and not w.join_fair("RE0001"))
        assert(not w.consign("RE0001", "PR001", 1) and not w.contracts_can_accept())
        assert(not w.restore_market_trial_checkpoint(w.make_market_trial_checkpoint()).ok)
        scene.free()
    print("A-01 sandbox startup/boundaries OK")
    quit()
