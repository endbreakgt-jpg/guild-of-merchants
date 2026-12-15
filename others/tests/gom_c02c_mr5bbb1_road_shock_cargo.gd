extends "res://others/tests/gom_c02c_mr5b1_carrier_run.gd"
## Isolated settlement fixture. Hold automatic decisions and advance the market only.


func step_market(close: bool):
    var ids: Variant = ["RT01"] if close else null
    var next = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),
        {},false,"",ids,false,{},true)
    assert(next.ok)
    w._adopt_market_day(next)
    if close:
        m.closed_edges = ids
        m.background.closed_edges = ids
        m._adj = w.adj.duplicate(true)
        m._adj.RE0001.erase("RE0002")
        m._adj.RE0002.erase("RE0001")
        var cfg = m.core._regional_settings
        assert(m.roads.configure(cfg.cities,cfg.roads,cfg.costs,ids))
    m._freeze()
    assert(m.background.process(m,true))


func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    scene.background = "background_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    var bg = m.background
    for i in 2:
        assert(bg.process(m,false))
        step_market(false)
    var src := "RE0001"
    var dst := "RE0002"
    var sell := "RE0001/free/PR001/sell"
    var buy := "RE0002/industry:RE0002:SAWMILL/PR001/buy"
    var book = m.core._purpose_book.open
    var offers = m.core._regional_offers
    var line := {"pid":"PR001","purpose":book[buy].purpose,"buy":buy,"sell":sell,
        "buy_id":book[buy].id,"sell_id":book[sell].id,"buy_day":book[buy].issued,
        "sell_day":book[sell].issued,"size":w.products.PR001.size,"quantity":1,
        "ask":offers[sell].price,"bid":offers[buy].price}
    var a = m._actor("NPC01")
    m.active_id = a.id
    var t = m.dispatch._offer(m,a,{"dest":dst,"cart":[line]},[])
    assert(not t.is_empty() and m.dispatch._commit(m,a,t,false,""))
    m.active_id = "NPC02"
    assert(m._depart_for("NPC02",m._move_for("NPC02",src)))
    m.active_id = ""
    assert(m.depart(m.move_quote(dst)))
    # Force one integer slot without changing prices, orders, or in-flight records.
    bg.ticks.RT01 = 79
    assert(bg.process(m,false) and bg.cargo.size() == 1)
    assert(bg.cargo.values()[0].route == "RT01")
    assert(m.core._purpose_book.reservations.size() == 2)
    step_market(true)
    assert(m.valid_funds(w._market_trial_funds()) and not m.dispatch.deliver(m,a))
    assert(bg.process(m,false))
    step_market(false)
    assert(w.day == 123 and bg.cargo.is_empty() and not bg.process(m,true))
    assert(m._arrive(w.player) and m._arrive(m._actor("NPC02")))
    assert(m.dispatch.deliver(m,a) and not m.dispatch.deliver(m,a))
    assert(a.city == dst and w.player.city == dst and m._actor("NPC02").city == src)
    assert(m.core._purpose_book.reservations.is_empty() and m.valid_funds(w._market_trial_funds()))
    print("cargo PASS ",w.day," ",randi())
    scene.free()
    quit()
