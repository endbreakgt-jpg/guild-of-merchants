extends SceneTree

func _initialize():
    call_deferred("check")


func check():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    assert(scene.market==null and scene.world==null and not scene.startup_error.is_empty())
    print("REJECT PASS ",scene.startup_error)
    scene.free()
    quit()
