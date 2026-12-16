extends "res://others/tests/gom_c02c_mr5b2a_relay_foundation_run.gd"


func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    var r = m.relay
    var bg = m.background
    m._actor("NPC03").city = "RE0013"
    m._actor("NPC05").city = "RE0013"
    m._actor("NPC08").city = "RE0012"
    var req := {"first":"NPC03","second":"NPC08","hub":"RE0012","path":["RE0013","RE0012","RE0010"],
        "sell":"RE0013/free/PR012/sell","buy":"RE0010/household/PR012/buy","quantity":1,"origin":"sell"}
    var relay = r.quote(m,req)
    print("relay ",relay.get("reason","ok"))
    assert(relay.ok)
    var reader = m.npc_intel.NPC05
    var report: Dictionary = reader._observe(w,"RE0012")
    report.received_day = w.day
    reader._visits.RE0012 = report
    var plan = preload("res://scripts/mr5b_policy.gd").choose(m.dispatch.payload(m,"NPC05"))
    print("direct ",plan)
    assert(plan.get("dest")=="RE0012" and not plan.cart.is_empty())
    var trip = m.dispatch._offer(m,m._actor("NPC05"),plan,[])
    assert(not trip.is_empty() and trip.jobs.any(func(j): return j.sell==req.sell))
    bg.ticks.RT25 = 80-bg.roads.RT25.rank2*bg._factor
    var selected = bg.select_jobs(m,bg.quotas(w.day,bg._factor).slots)
    print("background ",selected.jobs)
    assert(selected.jobs.size()==1 and selected.jobs[0].sell==req.sell)
    out = FileAccess.open(OS.get_cmdline_user_args()[0],FileAccess.WRITE)
    write({"initial":frame(),"master":m.core._metadata,"areas":m.areas,"fixture":true,"seed":40401})
    assert(bg.process(m,false) and bg.shipment.jobs.size()==1)
    var checksum := JSON.stringify(frame(),"",true,true)
    assert(not r.accept(m,relay) and not r.quote(m,req).ok)
    m.active_id = "NPC05"
    assert(not m.dispatch._commit(m,m._actor("NPC05"),trip,false,""))
    m.active_id = ""
    assert(JSON.stringify(frame(),"",true,true)==checksum and m.valid_funds(w._market_trial_funds()))
    write(frame().merged({"npc":[],"arrivals":[],"flows":{},"decisions":[],
        "shipment":bg.shipment,"received":{"jobs":[]},"us":0}))
    write({"complete":true,"day":w.day,"rng":randi()})
    print("competition PASS ",w.day)
    out.close()
    scene.free()
    quit()
