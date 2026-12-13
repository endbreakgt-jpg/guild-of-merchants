extends SceneTree


func _initialize():
    call_deferred("test")


# Non-restorable comparison digest only. No checkpoint leaves the sandbox.
func digest(w: World) -> String:
    var trial = w._market_trial
    var state = trial.checkpoint(w.day, w.turn, w.stock, w.price, w._market_trial_funds())
    return trial.checkpoint_json(state).sha256_text()


func test():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    root.add_child(scene)
    var w: World = scene.world
    var detail := OS.get_cmdline_user_args()[0] == "full"
    print("opening ", digest(w))
    for day in range(120, 128):
        var start := Time.get_ticks_usec()
        var report = scene.market.advance(detail, "", true)
        var elapsed := Time.get_ticks_usec() - start
        assert(report.ok and report.day == day and report.projection_days.size() == 24)
        print("state ", day, " ", digest(w), " ", elapsed, " ", report.projection_days.values().reduce(func(a,b): return a+b))
    print("rng ", randi())
    scene.free()
    quit()
