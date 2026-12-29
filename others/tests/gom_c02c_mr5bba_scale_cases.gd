extends SceneTree

func _initialize():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    var arg := "--mr5bb-factor="
    assert(scene._factor([arg+"0.025"]) < 0)
    scene.competition = "carrier_v1"
    scene.background = "background_v1"
    assert(scene._factor([]) == 2)
    assert(scene._factor([arg+"0.05"]) == 2 and scene._factor([arg+"0.025"]) == 1)
    for bad in ["", "0.1", "0.050", "-1", "nan"]:
        assert(scene._factor([arg+bad]) < 0)
    assert(scene._factor([arg+"0.05", arg+"0.025"]) < 0)
    scene.render = true
    root.add_child.call_deferred(scene)
    verify.call_deferred(scene)

func verify(scene):
    var bg = scene.market.background
    await process_frame
    await process_frame
    assert(scene.get_node("SandboxView")._guide.message.text.contains("基礎物流 0.025"))
    assert(bg.coefficient() == "0.025" and not bg.configure(scene.world,2))
    assert(not scene.world.save_to_slot(1) and bg.roads.size() == 30)
    for factor in [1,2,4]:
        var trial = bg.get_script().new()
        assert(trial.configure(scene.world))
        var slots := 0
        for day in range(119,239):
            var q: Dictionary = trial.quotas(day,factor)
            for v in q.slots.values():
                slots += v
            trial.ticks = q.ticks
            trial.last_day = day
        assert(slots == {1:364,2:738,4:1476}[factor])
    print("scale OK ", randi())
    scene.free()
    quit()
