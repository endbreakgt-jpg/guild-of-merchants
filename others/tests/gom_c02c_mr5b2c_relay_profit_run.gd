extends "res://others/tests/gom_c02c_mr5b2a_relay_foundation_run.gd"


func play():
    var args := OS.get_cmdline_user_args()
    var count := int(args[1])
    var audit := not args.has("fast")
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    assert(m.ready() and m.relay != null)
    out = FileAccess.open(args[0],FileAccess.WRITE)
    write({"initial":frame(),"master":m.core._metadata,"areas":m.areas,"settings":w._market_trial_options,
        "geo":JSON.stringify([w.cities,w.routes,w.city_ports,w._warehouse.definitions],"",true,true).sha256_text(),
        "profit":m.profit_mode,"auto":m.auto_enabled,"scale":m.background.coefficient() if m.background != null else "off","seed":40401})
    for i in count:
        var start := Time.get_ticks_usec()
        var step: Dictionary = m.advance(false,"",audit)
        if not step.get("ok",false) or not m.valid_funds(w._market_trial_funds()):
            push_error("auto stopped "+m.stopped+" "+str(m.relay.error))
            quit(1)
            return
        var row := frame()
        if audit:
            for e in m.npc_events:
                e.erase("session")
            row.merge({"npc":m.npc_events,"arrivals":m.dispatch.arrivals,"flows":step.flows,"decisions":m.decisions,
                "shipment":m.background.shipment if m.background != null else {"jobs":[]},
                "received":m.background.arrival if m.background != null else {"jobs":[]},
                "morning":opening(),"us":Time.get_ticks_usec()-start,"projection":step.projection_days})
        write(row)
        print("DAY ",w.day," parents ",m.relay.snapshot().size())
    write({"complete":true,"day":w.day,"rng":randi()})
    out.close()
    print("autonomy PASS ",w.day)
    scene.free()
    quit()
