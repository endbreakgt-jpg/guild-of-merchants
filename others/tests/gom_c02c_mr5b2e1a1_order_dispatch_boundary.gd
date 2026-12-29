extends "res://others/tests/gom_c02c_mr5b2b_relay_autonomy_run.gd"

func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    assert(m.profit_mode=="guard_v1")
    for i in 3:
        assert(m.advance().ok)
    var step = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
    assert(step.ok)
    w._adopt_market_day(step)
    m._freeze()
    var a = m._actor("NPC03")
    if a.enroute:
        assert(m.dispatch.deliver(m,a))
    assert(a.city=="RE0006")
    var reader = m.npc_intel.NPC03
    reader._visits.RE0008 = reader._observe(w,"RE0008")
    var plan = preload("res://scripts/mr5b_policy.gd").choose(m.dispatch.payload(m,a.id))
    # Isolate report expiry, transit, prior order removal, and budget on this cart.
    assert(plan.cart.size()==2 and plan.cart[1].ask==24)
    var key: String = plan.cart[1].buy
    var report: Dictionary = reader._visits.RE0008.duplicate(true)
    reader._received.erase("RE0008")
    reader._visits.RE0008.observed_day = w.day-13
    assert(reader.known(w,a,"RE0008").rows.has(key))
    reader._visits.RE0008.observed_day = w.day-14
    assert(reader.known(w,a,"RE0008").rows.is_empty())
    reader._visits.RE0008 = report
    var entry := {}
    var moving: Dictionary = a.duplicate(true)
    moving.enroute = true
    moving.arrival_day = w.day+1
    var arrival = a.arrival_day
    a.enroute = true
    a.arrival_day = moving.arrival_day
    assert(m.dispatch.act(m,a.id,entry) and entry.reason=="transit")
    a.enroute = false
    a.arrival_day = arrival
    var full: Dictionary = m.dispatch._offer(m,a,plan,[])
    assert(full.jobs.size()==2)
    var prior = m.core._purpose_book.open[key]
    m.core._purpose_book.open.erase(key)
    var refused := []
    assert(m.dispatch._offer(m,a,plan,refused).is_empty())
    assert(refused[0]==[key,"stale"] and refused.back()[1]=="loss")
    m.core._purpose_book.open[key] = prior
    var cash: float = w.city_private.RE0008
    w.city_private.RE0008 = 0.0
    refused.clear()
    assert(m.dispatch._offer(m,a,plan,refused).is_empty())
    assert(refused[0][1]=="budget")
    w.city_private.RE0008 = cash
    print("BOUNDARY PASS")
    scene.free()
    quit()
