extends "res://others/tests/gom_c02c_mr5b2b_relay_autonomy_run.gd"


# Artificial received report and rear placement; real orders, real NPC phase.
func play():
    var args := OS.get_cmdline_user_args()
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
    var selection = probe.choose(data)
    print("fixture candidates ",selection.candidates.size()," ", selection.counts)
    if not selection.candidates.is_empty():
        print("best ",selection.candidates[0])
    assert(not selection.candidates.is_empty())
    var candidate: Dictionary = selection.candidates[0]
    var signature := JSON.stringify(frame(),"",true,true)
    assert(not r.try_candidate(m,candidate).ok)
    m._auto_candidate = candidate
    m._auto_serial = m.serial
    assert(not r.try_candidate(m,candidate.duplicate(true)).ok)
    m._auto_serial -= 1
    assert(not r.try_candidate(m,candidate).ok)
    m._auto_serial = m.serial
    var price: float = m.core._regional_offers[candidate.request.buy].price
    m.core._regional_offers[candidate.request.buy].price = price*0.5
    assert(probe.choose(probe.payload(m,"NPC01")) == selection)
    assert(r.try_candidate(m,candidate).reason=="bid")
    m.core._regional_offers[candidate.request.buy].price = price
    candidate.buy_id += 1
    assert(r.try_candidate(m,candidate).reason=="stale")
    candidate.buy_id -= 1
    assert(JSON.stringify(frame(),"",true,true)==signature)
    for fault in ["finance","goods","receipt","forecast","commit"]:
        var denied = r.try_candidate(m,candidate,fault)
        assert(not denied.ok and denied.fatal and JSON.stringify(frame(),"",true,true)==signature)
    m._auto_candidate = {}
    m._auto_serial = -1
    m._npc_phase = false
    m.active_id = ""
    m._turns = {}
    out = FileAccess.open(args[0],FileAccess.WRITE)
    write({"initial":frame(),"master":m.core._metadata,"areas":m.areas,"settings":w._market_trial_options,
        "geo":JSON.stringify([w.cities,w.routes,w.city_ports,w._warehouse.definitions],"",true,true).sha256_text(),
        "profit":m.profit_mode,"fixture":true,"seed":40401})
    m.morning_book = {"orders":m.core._purpose_book.open,"offers":m.core._regional_offers}
    m.morning_stock = {"stock":w.stock,"rows":m.core._purpose.rows,"protection":m.core._external.protection}
    assert(m._morning(""))
    m.busy = false
    print("first decisions ",m.decisions.map(func(e): return [e.actor,e.reason,e.get("relay",{})]))
    assert(not r.snapshot().is_empty())
    assert(r.snapshot()[1].pid=="PR010")
    write(frame().merged({"npc":m.npc_events,"arrivals":m.dispatch.arrivals,"decisions":m.decisions,
        "shipment":{"jobs":[]},"received":{"jobs":[]},"flows":{},"us":0,"morning":opening()}))
    while w.day<137 and r.snapshot()[1].state!="delivered":
        var result: Dictionary = m.advance(false,"",true)
        assert(result.get("ok",false) and m.valid_funds(w._market_trial_funds()))
        write(frame().merged({"npc":m.npc_events,"arrivals":m.dispatch.arrivals,"flows":result.flows,
            "decisions":m.decisions,"shipment":{"jobs":[]},"received":{"jobs":[]},"morning":opening(),"us":0}))
    assert(r.snapshot()[1].state=="delivered")
    write({"complete":true,"day":w.day,"rng":randi()})
    print("fixture PASS ",w.day)
    out.close()
    scene.free()
    quit()
