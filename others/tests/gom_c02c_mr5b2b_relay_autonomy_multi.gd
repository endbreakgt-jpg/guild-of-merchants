extends "res://others/tests/gom_c02c_mr5b2a_relay_foundation_run.gd"
const F = preload("res://scripts/finance_system.gd")


func play():
    var args := OS.get_cmdline_user_args()
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    var r = m.relay
    # Artificial positions and a five-unit depot. Real initial market orders.
    m._actor("NPC03").city = "RE0008"
    m._actor("NPC09").city = "RE0008"
    m._actor("NPC05").city = "RE0012"
    m._actor("NPC08").city = "RE0012"
    r._depots.RE0012.capacity = 5
    out = FileAccess.open(args[0],FileAccess.WRITE)
    var req1 := {"first":"NPC03","second":"NPC05","hub":"RE0012","path":["RE0008","RE0009","RE0010","RE0012","RE0013","RE0015"],
        "sell":"RE0008/free/PR028/sell","buy":"RE0015/household/PR028/buy","quantity":1,"origin":"sell"}
    var req2 := {"first":"NPC09","second":"NPC08","hub":"RE0012","path":["RE0008","RE0009","RE0010","RE0012","RE0024"],
        "sell":"RE0008/free/PR030/sell","buy":"RE0024/household/PR030/buy","quantity":1,"origin":"sell"}
    var first = r.quote(m,req1)
    var second = r.quote(m,req2)
    assert(first.ok and second.ok and first.load+second.load==5)
    var duplicate := req2.merged({"path":req1.path,"sell":req1.sell,"buy":req1.buy},true)
    assert(r.quote(m,duplicate).ok)
    var excess: float = w.city_private.RE0008-maxf(first.price.costs,second.price.costs)-1.0
    var artificial := [F.leg(F.private_account("RE0008"),F.private_account("RE0001"),excess,"fixture")]
    var prepared := F._prepare_settlement(w,artificial,{},false,false,true)
    assert(prepared.ok)
    m._settle(prepared.writes)
    write({"initial":frame(),"master":m.core._metadata,"areas":m.areas,"fixture":true,"seed":40401})
    assert(r.accept(m,first) and not r.accept(m,second))
    assert(r.quote(m,duplicate).reason=="order")
    assert(r.quote(m,req2).reason=="budget")
    artificial = [F.leg(F.private_account("RE0001"),F.private_account("RE0008"),excess,"fixture")]
    prepared = F._prepare_settlement(w,artificial,{},false,false,true)
    assert(prepared.ok)
    m._settle(prepared.writes)
    second = r.quote(m,req2)
    assert(second.ok)
    var checksum := JSON.stringify(frame(),"",true,true)
    assert(not r.accept(m,second,"finance") and JSON.stringify(frame(),"",true,true)==checksum)
    assert(r.accept(m,second) and r.capacity("RE0012").free==0)
    assert(not r.quote(m,req1).ok and not r.quote(m,req2).ok)
    emit_row({},artificial)
    var moved := 0.0
    while w.day<136:
        var next: Dictionary = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"",null,true)
        assert(next.ok)
        w._adopt_market_day(next)
        m._freeze()
        var legs := []
        if w.day in [130,131]:
            var available: float = w.city_private.RE0008
            var amount := available-(0.02 if w.day==130 else 0.05)
            moved += amount
            if amount>=0:
                legs.append(F.leg(F.private_account("RE0008"),F.private_account("RE0001"),amount,"fixture"))
            else:
                legs.append(F.leg(F.private_account("RE0001"),F.private_account("RE0008"),-amount,"fixture"))
        elif w.day==132:
            legs.append(F.leg(F.private_account("RE0001"),F.private_account("RE0008"),moved,"fixture"))
        if not legs.is_empty():
            var finance := F._prepare_settlement(w,legs,{},false,false,true)
            assert(finance.ok)
            m._settle(finance.writes)
        m.busy = true
        var holds := [2] if w.day==120 else ([1,2] if w.day>=124 and w.day<132 else [])
        assert(r.process(m,holds))
        m.busy = false
        assert(m.valid_funds(w._market_trial_funds()))
        if w.day==124:
            assert(r.capacity("RE0012").used==2 and r.capacity("RE0012").reserved==3)
        if w.day==131:
            var a = r.snapshot()[1]
            var b = r.snapshot()[2]
            assert(not a.arrears.is_empty() and not b.arrears.is_empty() and r.capacity("RE0012").used==5)
            assert(absf(w.city_private.RE0008)<1e-8)
            assert(absf(a.extra_paid-0.07)<1e-8 and absf(b.extra_paid)<1e-8)
        if w.day==132:
            assert(r.snapshot()[1].arrears.is_empty() and r.snapshot()[2].arrears.is_empty())
        emit_row(next.report.flows,legs)
    assert(r.snapshot()[1].state=="delivered" and r.snapshot()[2].state=="delivered")
    write({"complete":true,"day":w.day,"rng":randi()})
    out.close()
    print("multi PASS ",w.day)
    scene.free()
    quit()


func emit_row(flows: Dictionary,legs: Array):
    write(frame().merged({"npc":[],"arrivals":[],"flows":flows,"decisions":[],
        "shipment":{"jobs":[]},"received":{"jobs":[]},"fixture_legs":legs,"us":0}))
