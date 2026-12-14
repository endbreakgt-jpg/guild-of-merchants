extends "res://others/tests/gom_c02c_mr5b1_carrier_run.gd"
## Compare UI against the uninterrupted trip at identical departure and ETA.
var notices := 0
var reached := 0


func play():
    var args := OS.get_cmdline_user_args()
    var render := args[0] == "ui"
    root.size = Vector2i(1280,720)
    for i in (3 if render else 1):
        var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
        scene.competition = "carrier_v1"
        scene.render = render
        root.add_child(scene)
        m = scene.market
        w = scene.world
        scene.competition = "off"
        assert(m.ready() and m.areas.size() == 6 and scene.competition == "carrier_v1")
        var ui = scene.get_node_or_null("SandboxView")
        for j in 4:
            await process_frame
        if render:
            assert(ui._guide.message.text.contains("物流6人") and ui._guide.step == 6)
        if i < 2 and render:
            scene.free()
            continue
        w.world_updated.connect(func(): notices += 1)
        w.player_arrived.connect(func(_c): reached += 1)
        assert(m.depart(m.move_quote("RE0002")))
        for j in 4:
            await process_frame
        var initial := digest()
        var prefix := []
        var start := Time.get_ticks_usec()
        for j in 7:
            if render:
                ui._day.pressed.emit()
                ui._day.pressed.emit()
                while ui._busy:
                    await process_frame
            else:
                assert(m.advance().ok)
            prefix.append(Time.get_ticks_usec()-start)
            assert(m.ready() and w.day == 120+j and notices == j+2)
        assert(reached == 1 and not w.save_to_slot(1))
        out = FileAccess.open(args[1],FileAccess.WRITE)
        write({"source":args[2], "initial":initial, "digest":digest(), "prefix_us":prefix,
            "day":w.day, "complete":true, "rng":randi()})
        out.close()
        scene.free()
    quit()
