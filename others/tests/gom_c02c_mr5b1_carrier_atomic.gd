extends "res://others/tests/gom_c02c_mr5b1_carrier_run.gd"
var signals := 0


func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.competition = "carrier_v1"
    scene.render = false
    root.add_child(scene)
    w = scene.world
    m = scene.market
    w.world_updated.connect(func(): signals += 1)
    var d = m.dispatch
    var a: Dictionary = m._actor("NPC01")
    for i in 4:
        var daily: Dictionary = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
        assert(daily.ok)
        w._adopt_market_day(daily)
        m._freeze()
    a.city = "RE0004"
    m.active_id = a.id
    var unseen: Dictionary = d.payload(m, a.id)
    assert(m.Carrier.choose(unseen).cart.is_empty())
    # Isolated observation fixture: capture genuine public neighbors as visits.
    var reader = m.npc_intel[a.id]
    for dest in w.adj[a.city]:
        reader._visits[dest] = reader._observe(w, dest)
    var data: Dictionary = d.payload(m, a.id)
    var plan: Dictionary = m.Carrier.choose(data)
    assert(not plan.cart.is_empty())
    var line: Dictionary = plan.cart[0]
    var order: Dictionary = m.core._purpose_book.open[line.buy]
    var original: int = order.id
    order.id = -1
    assert(m.Carrier.choose(d.payload(m, a.id)) == plan)
    assert(d._offer(m, a, plan, []).jobs.size() < plan.cart.size() if plan.cart.size() > 1 else d._offer(m, a, plan, []).is_empty())
    order.id = original
    var trip: Dictionary = d._offer(m, a, plan, [])
    assert(not trip.is_empty())
    compare(trip, false)
    var before := digest()
    for fault in ["quote","finance","goods","receipt","forecast","commit"]:
        assert(not d._commit(m, a, trip, false, fault))
        assert(digest() == before and signals == 0)
    assert(d._commit(m, a, trip, false, ""))
    assert(not d._commit(m, a, trip, false, "") and a.cargo.is_empty())
    m.active_id = ""
    assert(m.valid_funds(w._market_trial_funds()) and not w.restore_market_trial_checkpoint({}).ok)
    var key := "RE0001/free/PR001/sell"
    w.player.city = a.city
    for candidate in m.core._purpose_book.open:
        if candidate.begins_with(a.city + "/free/"):
            key = candidate
            break
    var q: Dictionary = m.quote(key, 1)
    if not q.is_empty() and q.limit > 0:
        var left: Dictionary = m._goods(q)
        var right: Dictionary = m._goods(q)
        assert(m._replan(left,q) and m._replan(right,q,true) and left.book == right.book and left.external == right.external)
    while w.day < trip.eta:
        var next: Dictionary = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
        assert(next.ok)
        w._adopt_market_day(next)
        m._freeze()
    compare(trip, true)
    before = digest()
    for fault in ["finance","goods","receipt","forecast","commit"]:
        assert(not d.deliver(m, a, fault) and digest() == before)
    assert(d.deliver(m, a) and not d.deliver(m, a))
    assert(d.escrow(m) == 0 and signals == 0 and m.valid_funds(w._market_trial_funds()))
    print("atomic OK ",trip.jobs.size()," ",randi())
    scene.free()
    quit()


func compare(trip: Dictionary, delivery: bool):
    var x: Dictionary = m.dispatch._market(m, trip, delivery, "")
    var y: Dictionary = m.dispatch._market(m, trip, delivery, "", true)
    assert(x.scans == (1 if delivery else 2) and y.scans == 24)
    for field in ["stock","price","book","offers","external","changes","closed"]:
        assert(x[field] == y[field], field)
    assert(x.purpose.rows == y.purpose.rows)
    for c in [trip.dest] if delivery else [trip.src,trip.dest]:
        assert(x.deferred[c] == y.deferred[c])
