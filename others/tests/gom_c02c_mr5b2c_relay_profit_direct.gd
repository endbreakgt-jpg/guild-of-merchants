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
    print("mixed ",plan)
    assert(plan.dest=="RE0008" and plan.cart.size()>=2)
    var original := JSON.stringify(frame(),"",true,true)
    var full = m.dispatch._offer(m,a,plan,[])
    assert(full.jobs.size()>=2)
    # Keep one small valid line. Other lines refer to stale order IDs.
    for i in range(1,plan.cart.size()):
        plan.cart[i].buy_id += 1
    var rejected := []
    assert(m.dispatch._offer(m,a,plan,rejected).is_empty())
    assert(rejected.back()[1]=="loss" and original==JSON.stringify(frame(),"",true,true))
    print("direct shrink PASS")
    scene.free()
    quit()
