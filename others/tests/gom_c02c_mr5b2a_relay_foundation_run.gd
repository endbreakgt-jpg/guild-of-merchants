extends "res://others/tests/gom_c02c_mr5b1_carrier_run.gd"

const REQUEST = {"path":["RE0009","RE0010","RE0012","RE0011","RE0014"],
    "first":"NPC03","second":"NPC09","hub":"RE0012","quantity":1,"origin":"sell",
    "sell":"RE0009/free/PR007/sell","buy":"RE0014/household/PR007/buy"}


func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    assert(m.ready() and m.relay != null)
    var offer = m.relay.quote(m,REQUEST)
    print("offer ",offer.get("reason","ok"))
    assert(offer.ok and m.relay.accept(m,offer))
    assert(m.valid_funds(w._market_trial_funds()))
    for i in 9:
        var step = m.advance(false,"",true)
        print(w.day," ",m.stopped," ",m.relay.snapshot()[1].state)
        assert(step.ok and m.valid_funds(w._market_trial_funds()))
    assert(m.relay.snapshot()[1].state == "delivered")
    print("accept OK ",randi())
    scene.free()
    quit()
