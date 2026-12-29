extends "res://others/tests/gom_c02c_mr5b1_carrier_run.gd"


func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    scene.background = "background_v1"
    root.add_child(scene)
    w = scene.world
    m = scene.market
    for i in 3:
        assert(m.advance().ok)
    # Only this fixture connects two real, non-adjacent markets and enlarges the public bid.
    var bg = m.background
    var buy := "RE0020/public/PR016/buy"
    var sell := "RE0014/free/PR016/sell"
    bg.roads = {"test":{"a":"RE0014","b":"RE0020","days":1,"rank2":80}}
    bg.ticks = {"test":0}
    var order: Dictionary = m.core._purpose_book.open[buy]
    order.open_qty = 3
    m.core._regional_offers[buy].quantity = 3
    var ask: float = m.core._regional_offers[sell].price
    var bid: float = m.core._regional_offers[buy].price
    m.core._regional_offers[buy].price = ask - 1
    var denied: Dictionary = bg.select_jobs(m, {"test":2})
    assert(denied.rejected.price > 0)
    m.core._regional_offers[buy].price = bid
    var public_cash: float = w.cities.RE0020.funds
    var private_cash: float = w.city_private.RE0020
    var src_cash: float = w.city_private.RE0014
    var old_quote: Dictionary = m.move_quote("RE0002")
    assert(bg.process(m,false) and not m.depart(old_quote))
    assert(bg.cargo.size() == 1 and bg.cargo.values()[0].quantity == 2)
    assert(w.cities.RE0020.funds == public_cash - ask * 2 and w.city_private.RE0020 == private_cash)
    assert(w.city_private.RE0014 == src_cash)
    var daily: Dictionary = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
    assert(daily.ok)
    w._adopt_market_day(daily)
    m._freeze()
    var replacement: Dictionary = m.core._purpose_book.open.get(buy,order).duplicate(true)
    replacement.id = m.core._purpose_book.next_order
    m.core._purpose_book.next_order += 1
    replacement.reserved = 0
    replacement.delivered = 0
    m.core._purpose_book.open[buy] = replacement
    m.core._regional_offers[buy] = {"order_id":replacement.id,"quantity":replacement.open_qty,"price":ask/2}
    assert(bg.process(m,true))
    var final_order: Dictionary = m.core._purpose_book.open.get(buy,m.closed.get(buy,{}))
    assert(final_order.id == replacement.id and final_order.delivered == 0)
    assert(w.city_private.RE0014 == src_cash + ask * 2 and bg.cargo.is_empty())
    assert(m.valid_funds(w._market_trial_funds()))
    print("public OK ", w.day, " ", randi())
    scene.free()
    quit()
