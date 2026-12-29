extends "res://others/tests/gom_c02c_mr5b2e1a2_carrier_position_local.gd"


func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    for i in 4:
        assert(m.advance().ok)
    var id := "NPC01"
    var actor = m._actor(id)
    assert(actor.enroute and actor.arrival_day==124 and actor.dest=="RE0001")
    var step = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
    assert(step.ok)
    w._adopt_market_day(step)
    m._freeze()
    m._npc_phase = true
    m.active_id = id
    m._turns = {id:"active"}
    var orders = m.core._purpose_book.open
    var offers = m.core._regional_offers
    var saved = orders.duplicate(true)
    var prices = offers.duplicate(true)
    var key := "RE0002/industry:RE0002:SAWMILL/PR001/buy"
    orders.erase(key)
    offers.erase(key)
    assert(m.dispatch.deliver(m,actor))
    m._visit(id)
    var plan = m.Carrier.choose(m.dispatch.payload(m,id))
    assert(plan.cart.size()==2 and plan.cart[0].buy==key)
    for problem in ["stale","price","protection"]:
        if problem=="price":
            offers[key].price = 0.01
        if problem=="protection":
            orders[key].open_qty = 0
            offers[key].quantity = 0
        var rejected := []
        var trip = m.dispatch._offer(m,actor,plan,rejected)
        print(problem," ",rejected)
        assert([key,problem] in rejected)
        for job in trip.get("jobs",[]):
            assert(job.buy!=key)
        orders[key] = saved[key].duplicate(true)
        offers[key] = prices[key].duplicate(true)
    # Both buyers have disappeared. Formal rejection cannot cause a new sales move.
    for line in plan.cart:
        orders.erase(line.buy)
        offers.erase(line.buy)
    var denied = entry()
    assert(m.dispatch.act(m,id,denied))
    assert(not denied.has("position") and not actor.enroute and denied.rejected.size()==2)
    m.core._purpose_book.open = saved
    m.core._regional_offers = prices
    m.dispatch.inquiries.erase(id)
    var accepted = entry()
    assert(m.dispatch.act(m,id,accepted))
    assert(not accepted.has("position") and actor.carrier_job.jobs.size()==2)
    print("formal rejection and mixed PASS")
    scene.free()
    quit()
