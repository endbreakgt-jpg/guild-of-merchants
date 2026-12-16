extends SceneTree


func _initialize():
    call_deferred("play")


func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    var auto := "--mr5b2b=auto_v1"
    assert(scene._auto([auto],"relay_v1") == "invalid")
    scene.competition = "carrier_v1"
    assert(scene._auto([auto],"relay_v1") == "auto_v1")
    assert(scene._auto([auto],"") == "invalid")
    assert(scene._auto([auto,auto],"relay_v1") == "invalid")
    assert(scene._auto(["--mr5b2b"],"relay_v1") == "invalid")
    assert(scene._auto(["--mr5b2b=x"],"relay_v1") == "invalid")
    assert(scene._auto(["--mr5b2b=off"],"") == "off")
    assert(scene._auto([],"relay_v1") == "")
    scene.render = false
    root.add_child(scene)
    assert(scene.market != null and scene.market.auto_enabled and scene.market.relay != null)
    assert(not scene.market.auto_turn("NPC03") and not scene.market.auto_partner("NPC09"))
    assert(not scene.world.save_to_slot(1))
    print("mode PASS ",randi())
    scene.free()
    quit()
