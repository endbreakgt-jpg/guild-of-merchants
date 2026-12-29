extends "res://others/tests/gom_c02c_mr5b2a_relay_foundation_cases.gd"


# Synthetic placement, bid, liquidity and depot limit. Real UI day boundary.
func play():
    root.size = Vector2i(1280,720)
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.competition = "carrier_v1"
    scene.background = "background_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    var r = m.relay
    var req := {"path":["RE0013","RE0012","RE0011"],"first":"NPC03","second":"NPC09",
        "hub":"RE0012","buy":"RE0011/household/PR012/buy","sell":"RE0013/free/PR012/sell",
        "quantity":1,"origin":"buy"}
    m._actor("NPC03").city = "RE0013"
    m.core._regional_offers[req.buy].price = 40.0
    var offer = r.quote(m,req)
    assert(offer.ok)
    r._depots.RE0012.capacity = offer.load-1
    assert(not r.accept(m,offer))
    r._depots.RE0012.capacity = offer.load
    var saved = w.city_private.RE0011-offer.price.goods
    transfer("RE0011","RE0001",saved)
    assert(not r.accept(m,offer))
    transfer("RE0001","RE0011",saved)
    var old = m.core._purpose_book.open[req.buy].duplicate(true)
    var bid = m.core._regional_offers[req.buy].duplicate(true)
    assert(r.accept(m,offer) and r.capacity(req.hub).free==0)
    var book = m.core._purpose_book
    var original = book.open.duplicate(true)
    var original_offers = m.core._regional_offers.duplicate(true)
    old.id = book.next_order
    book.next_order += 1
    book.open[req.buy] = old
    bid.order_id = old.id
    m.core._regional_offers[req.buy] = bid
    var next = m.dispatch._market(m,{"dest":"RE0011","jobs":[r.snapshot()[1]]},true,"")
    assert(not next.is_empty())
    var reopened = next.book.open.get(req.buy,next.closed.get(req.buy,{}))
    assert(reopened.id==old.id and reopened.delivered==old.delivered)
    book.open = original
    m.core._regional_offers = original_offers
    book.next_order -= 1
    var ui = scene.get_node("SandboxView")
    for i in 4:
        await process_frame
    assert(m.depart(m.move_quote("RE0002")))
    assert(w.player.enroute)
    for i in 3:
        ui._day.pressed.emit()
        ui._day.pressed.emit()
        while ui._busy:
            await process_frame
        assert(w.day==120+i)
    assert(not w.player.enroute and r.snapshot()[1].state=="delivered" and not w.save_to_slot(1))
    print("short PASS ",w.day," ",randi())
    scene.free()
    quit()
