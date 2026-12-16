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
    # Use a real source and destination at the initial market boundary.
    # The rotation starts with NPC09 on Day119, then NPC01/02/03.
    # Move NPC09 to a source with an eligible empty partner for this fixture
    # by instead using the Day120 morning after a core update.
    var step = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
    assert(step.ok)
    w._adopt_market_day(step)
    m._freeze()
    var rear: Dictionary = m._actor("NPC09")
    rear.city = "RE0013"
    var reader = m.npc_intel.NPC03
    var report: Dictionary = reader._observe(w,"RE0014")
    report.observed_day = w.day-1
    report.received_day = w.day
    reader._visits.RE0014 = report
    var probe = preload("res://scripts/mr5b_relay_policy.gd")
    m._npc_phase = true
    m.active_id = "NPC03"
    m._turns = {"NPC03":"active"}
    var data = probe.payload(m,"NPC03")
    var selection = probe.choose(data)
    print("fixture candidates ",selection.candidates.size()," ", selection.counts)
    if not selection.candidates.is_empty():
        print("best ",selection.candidates[0])
    m._npc_phase = false
    m.active_id = ""
    m._turns = {}
    out = FileAccess.open(args[0],FileAccess.WRITE)
    write({"initial":frame(),"master":m.core._metadata,"areas":m.areas,"settings":w._market_trial_options,
        "geo":JSON.stringify([w.cities,w.routes,w.city_ports,w._warehouse.definitions],"",true,true).sha256_text(),
        "fixture":true,"seed":40401})
    m.morning_book = {"orders":m.core._purpose_book.open,"offers":m.core._regional_offers}
    m.morning_stock = {"stock":w.stock,"rows":m.core._purpose.rows,"protection":m.core._external.protection}
    assert(m._morning(""))
    m.busy = false
    print("first decisions ",m.decisions.map(func(e): return [e.actor,e.reason,e.get("relay",{})]))
    assert(not r.snapshot().is_empty())
    write(frame().merged({"npc":m.npc_events,"arrivals":m.dispatch.arrivals,"decisions":m.decisions,
        "shipment":{"jobs":[]},"received":{"jobs":[]},"flows":{},"us":0,"morning":opening()}))
    var end := w.day+12
    while w.day < end:
        var step2: Dictionary = m.advance(false,"",true)
        assert(step2.get("ok",false) and m.valid_funds(w._market_trial_funds()))
        write(frame().merged({"npc":m.npc_events,"arrivals":m.dispatch.arrivals,"flows":step2.flows,
            "decisions":m.decisions,"shipment":{"jobs":[]},"received":{"jobs":[]},"morning":opening(),"us":0}))
        if r.snapshot().values()[0].state=="delivered":
            break
    assert(r.snapshot().values()[0].state=="delivered")
    write({"complete":true,"day":w.day,"rng":randi()})
    print("fixture PASS ",w.day)
    out.close()
    scene.free()
    quit()
