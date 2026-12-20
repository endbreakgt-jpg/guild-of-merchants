extends "res://others/tests/gom_c02c_mr5b2e1a2_carrier_position_local.gd"


# Stage two real arrivals in reverse turn order and give the peer a public report.
func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    for i in 2:
        assert(m.advance().ok)
    var step = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
    assert(step.ok)
    w._adopt_market_day(step)
    m._freeze()
    for npc in w.traders:
        if npc.enroute and npc.arrival_day==w.day:
            if m.areas.has(npc.id):
                assert(m.dispatch.deliver(m,npc))
            else:
                assert(m._arrive(npc))
    var a = m._actor("NPC08")
    var peer = m._actor("NPC03")
    m._npc_phase = true
    m.active_id = a.id
    m._turns = {a.id:"active"}
    var first = entry()
    first.actor = a.id
    assert(m.dispatch.act(m,a.id,first))
    print("first ",first.reason)
    assert(first.reason=="reposition" and a.dest==peer.city)
    var target = first.position.best
    var reader = m.npc_intel[peer.id]
    reader._visits[target.z] = reader._observe(w,target.z)
    var wanted = target.cart.map(func(x): return x.buy_id)
    var panel = reader._visits[target.z].rows
    for key in panel.keys():
        if not panel[key].id in wanted:
            panel.erase(key)
    print("filtered peer ",wanted," ",panel.keys())
    m.active_id = peer.id
    m._turns = {a.id:"reposition",peer.id:"active"}
    var second = entry()
    second.actor = peer.id
    assert(m.dispatch.act(m,peer.id,second))
    print("peer ",second.reason," ",peer.dest," ",second.rejected)
    assert(second.reason=="loaded" and peer.dest==target.z)
    var taken := []
    for j in peer.carrier_job.jobs:
        if j.buy_id in target.cart.map(func(x): return x.buy_id):
            taken.append(j.buy_id)
    assert(not taken.is_empty())
    while w.day<124:
        var next = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
        assert(next.ok)
        w._adopt_market_day(next)
        m._freeze()
        for npc in w.traders:
            if npc.enroute and npc.arrival_day==w.day:
                if m.areas.has(npc.id):
                    assert(m.dispatch.deliver(m,npc))
                else:
                    assert(m._arrive(npc))
    m.active_id = a.id
    m._turns = {a.id:"active"}
    var decision = entry()
    decision.actor = a.id
    assert(m.dispatch.act(m,a.id,decision))
    print("taken ",taken," after arrival ",decision.reason," ",decision.rejected)
    for j in a.get("carrier_job",{}).get("jobs",[]):
        assert(j.buy_id not in taken)
    assert(m.valid_funds(w._market_trial_funds()))
    print("race PASS")
    scene.free()
    quit()
