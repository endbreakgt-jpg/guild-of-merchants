extends "res://others/tests/gom_c02c_mr5b1_carrier_run.gd"
## Audit and serialization run outside the step timer. UI mode yields at day boundaries.
var notifications := 0
var arrivals := 0


func play():
    var args := OS.get_cmdline_user_args()
    var kind := args[0]
    var count := int(args[1])
    var ui_mode := kind == "ui"
    var passive := kind in ["ui", "chain", "base"]
    var setup := Time.get_ticks_usec()
    mode = "A" if kind in ["A", "C"] else "B"
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    if kind not in ["A", "B", "base"]:
        scene.competition = "carrier_v1"
    scene.render = ui_mode
    root.size = Vector2i(1280, 720)
    root.add_child(scene)
    w = scene.world
    m = scene.market
    assert(m.ready() and w.day == 119)
    w.world_updated.connect(func(): notifications += 1)
    w.player_arrived.connect(func(_city): arrivals += 1)
    out = FileAccess.open(args[2], FileAccess.WRITE)
    if passive:
        assert(m.depart(m.move_quote("RE0002")))
    var ui = scene.get_node_or_null("SandboxView")
    for i in 4:
        await process_frame
    write({"kind": kind, "source": args[3], "schema": 1, "setup_us": Time.get_ticks_usec()-setup,
        "initial": digest(), "engine": Engine.get_version_info().string, "options": w._market_trial_options})
    var chain := []
    var since := Time.get_ticks_usec()
    for i in count:
        events = []
        plan = {}
        evidence = {}
        if not passive:
            act()
        var before := notifications
        var start := Time.get_ticks_usec()
        if ui_mode:
            ui._day.pressed.emit()
            ui._day.pressed.emit()
            while ui._busy:
                await process_frame
        else:
            assert(m.advance().ok)
        var elapsed := Time.get_ticks_usec() - start
        assert(notifications == before + 1 and w.day == 120+i and m.ready())
        var step := {"day": w.day, "us": elapsed, "count": notifications, "arrivals": arrivals,
            "events": events, "plan": plan, "intel": evidence, "deliveries": m.dispatch.arrivals, "npc": m.npc_events, "decisions": m.decisions}
        if m.background != null:
            step["background"] = [m.background.shipment, m.background.arrival]
        for e in m.npc_events:
            e.erase("session")
        if passive:
            step["prefix_us"] = Time.get_ticks_usec()-since
        var audit_start := Time.get_ticks_usec()
        step["digest"] = digest()
        step["audit_us"] = Time.get_ticks_usec()-audit_start
        if passive:
            chain.append(step)
        else:
            write(step)
    for step in chain:
        write(step)
    write({"complete": true, "rng": randi(), "day": w.day})
    out.close()
    scene.free()
    quit()
