extends "res://others/tests/gom_c02c_mr5a_profit_npc_run.gd"
## No digest, file writes or frames between synchronous steps. Same trip as the UI.
var signals := 0
var arrivals := 0


func play():
    var args := OS.get_cmdline_user_args()
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.competition = args[0]
    scene.render = false
    root.add_child(scene)
    w = scene.world
    m = scene.market
    assert(m.ready())
    w.world_updated.connect(func(): signals += 1)
    w.player_arrived.connect(func(_city): arrivals += 1)
    assert(m.depart(m.move_quote("RE0002")))
    for i in 4:
        await process_frame
    var initial := digest()
    var prefix := []
    var started := Time.get_ticks_usec()
    for i in 7:
        var report: Dictionary = m.advance()
        if not report.get("ok", false):
            quit(1)
            return
        prefix.append(Time.get_ticks_usec()-started)
    assert(signals == 8 and arrivals == 1 and w.day == 126)
    out = FileAccess.open(args[1], FileAccess.WRITE)
    write({"complete": true, "day": w.day, "prefix_us": prefix, "initial": initial,
        "digest": digest(), "source": args[2], "rng": randi()})
    out.close()
    scene.free()
    quit()
