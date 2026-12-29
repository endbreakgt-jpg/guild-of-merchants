extends "res://others/tests/gom_c02c_mr5b2e1a2_carrier_position_local.gd"


func fallback():
    var id := "NPC01"
    var a = m._actor(id)
    m.active_id = id
    m._turns = {id:"active"}
    m._npc_phase = true
    for kind in ["wait","explore","return"]:
        m.dispatch.visits[id] = {}
        if kind=="wait":
            for c in m.neighbors(a.city):
                m.dispatch.visits[id][c] = w.day
        if kind=="return":
            for c in m.areas[id]:
                if m.areas[id][c]==3:
                    a.city = c
                    break
        m._visit(id)
        var data = m.dispatch.payload(m,id)
        var old = m.Carrier.choose(data)
        assert(old.reason==kind)
        var e = entry()
        var ok = m.dispatch.act(m,id,e,"quote")
        assert(ok==(kind=="wait") and e.plan==old and e.position.best.is_empty())
        assert(not a.enroute)
        print("fallback ",kind)
    assert(m.route(a.city,"RE0023",0,id).is_empty())
    print("fallback PASS")


func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    if OS.get_cmdline_user_args().has("fallback"):
        fallback()
    else:
        # Prepare the known relay opportunity in the old trajectory, then enable A.
        assert(m.position_mode=="off")
        for i in 7:
            assert(m.advance().ok)
        m.position_mode = "reposition_v1"
        assert(m.advance().ok)
        var seen := false
        for e in m.decisions:
            if e.reason=="relay_accepted":
                assert(e.actor=="NPC01" and not e.has("position"))
                seen = true
        assert(seen)
        assert(m.advance().ok)
        seen = false
        for e in m.decisions:
            if e.reason=="relay":
                assert(not e.has("position"))
                seen = true
        assert(seen)
        print("relay priority PASS")
    scene.free()
    quit()
