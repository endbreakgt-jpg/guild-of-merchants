extends "res://others/tests/gom_c02c_mr5b2b_relay_autonomy_run.gd"


# Artificial received report and rear placement; real orders, real NPC phase.
func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    var r = m.relay
    # Advance the real market only, then stage two idle carriers and one public visit.
    for i in 5:
        var step = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
        assert(step.ok)
        w._adopt_market_day(step)
        m._freeze()
    m._actor("NPC01").city = "RE0006"
    m._actor("NPC03").city = "RE0008"
    for city in r._depots:
        if city!="RE0008":
            r._depots[city].capacity = 0
    var reader = m.npc_intel.NPC01
    var report: Dictionary = reader._observe(w,"RE0013")
    report.observed_day = w.day-1
    report.received_day = w.day
    reader._visits.RE0013 = report
    var probe = preload("res://scripts/mr5b_relay_policy.gd")
    m._npc_phase = true
    m.active_id = "NPC01"
    m._turns = {"NPC01":"active"}
    var data = probe.payload(m,"NPC01")
    var key := "RE0013/industry:RE0013:TANNERY/PR010/buy"
    var offer: Dictionary = m.core._regional_offers[key]
    var row: Dictionary = m.core._purpose_book.open[key]
    # Proxy for a household line. Hold path, order, cargo and actors fixed.
    row.open_qty = 2
    offer.quantity = 2
    m._auto_serial = m.serial
    data.reports.RE0013.rows[key].price = 36.0
    var candidate := {}
    for entry in probe.choose(data).candidates:
        if entry.request.buy==key and entry.request.origin=="buy" and entry.request.second=="NPC03":
            candidate = entry
            break
    assert(candidate.request.quantity==3 and candidate.ask==24)
    var request: Dictionary = candidate.request.duplicate(true)
    var panel := []
    for mult in [1.10,1.25,1.50,2.00,2.50]:
        var seen: float = 36.0*mult/1.10
        offer.price = 100.0
        var qty := 0
        for n in [2,1]:
            request.quantity = n
            var result = r._quote(m,request,true,seen)
            if result.ok:
                assert(is_equal_approx(result.bid,seen))
                assert(result.price.goods+result.price.costs<=seen*n)
                qty = n
                break
        panel.append(qty)
    assert(panel==[0,2,2,2,2])
    m._auto_candidate = candidate
    assert(not r.try_candidate(m,candidate).ok)
    candidate.bid = 37.0
    var accepted = r.try_candidate(m,candidate)
    assert(accepted.ok and accepted.quantity==2 and accepted.requested==3)
    print("QUOTE PASS ",panel)
    scene.free()
    quit()
