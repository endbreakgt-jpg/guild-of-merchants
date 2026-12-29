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
    # Two real order IDs, synthetic delayed bids. Only the second varies.
    assert(plan.cart.size()==2 and plan.cart[1].ask==24)
    var key: String = plan.cart[1].buy
    var offer: Dictionary = m.core._regional_offers[key]
    var original: float = offer.price
    var panel := []
    for mult in [1.10,1.25,1.50,2.00,2.50]:
        var copy: Dictionary = plan.duplicate(true)
        copy.cart[1].bid = 20.0*mult
        offer.price = 25.0*(1.0+(mult-1.0)*0.5)
        var rejected := []
        var before := JSON.stringify(frame(),"",true,true)
        var trip: Dictionary = m.dispatch._offer(m,a,copy,rejected)
        assert(before==JSON.stringify(frame(),"",true,true))
        if trip.is_empty():
            assert(rejected.back()[1]=="loss")
            panel.append(0)
        else:
            assert(trip.jobs.size()==2)
            assert(is_equal_approx(trip.jobs[1].bid,minf(offer.price,copy.cart[1].bid)))
            assert(trip.jobs[0].reward+trip.jobs[1].reward>=trip.fare.total)
            panel.append(trip.jobs.size())
    offer.price = original
    assert(panel==[0,2,2,2,2])
    print("MIXED PASS ",panel)
    scene.free()
    quit()
