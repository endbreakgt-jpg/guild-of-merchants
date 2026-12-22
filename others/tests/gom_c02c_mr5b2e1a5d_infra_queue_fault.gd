extends "res://others/tests/gom_c02c_mr5b2e1a5a_infra_transport.gd"


func run():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    var m = scene.market
    var b = m.background
    assert(b.preserve)
    for i in 4:
        assert(m.advance(true,"",true).ok)
    # Force the boundary on a genuine in-flight reservation, without committing another day.
    var j: Dictionary = b.cargo["2"]
    assert(j.state=="waiting" and j.path.edges[j.index]=="RT06")
    j.wait_since = m.w.day-7
    b.ticks.RT06 = 0
    assert(m.valid_funds(m.w._market_trial_funds()))
    var before = snapshot(m)
    var event := {"day":m.w.day,"resumed":[],"delayed":{},"ticks":Infra.Plan.charge(b.ticks,b.roads,[])}
    var held: Dictionary = b.resume_waiting(b.cargo.duplicate(true),event)
    assert(held.has("RT06") and event.delayed["2"]==j.eta+1)
    for fault in ["finance","receipt","forecast","goods"]:
        assert(not b.process(m,false,fault))
        assert(before==snapshot(m))
    assert(b.process(m,false))
    assert(b.ticks.RT06==event.ticks.RT06)
    assert(b.cargo["2"].eta==event.delayed["2"])
    assert(m.core._purpose_book.reservations["2"].eta==event.delayed["2"])
    scene.free()
    print("held fault PASS")
    quit()
