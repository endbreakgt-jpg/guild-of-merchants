extends "res://others/tests/gom_c02c_mr5b1_carrier_run.gd"

const REQUEST = {"path":["RE0009","RE0010","RE0012","RE0011","RE0014"],
    "first":"NPC03","second":"NPC09","hub":"RE0012","quantity":1,"origin":"sell",
    "sell":"RE0009/free/PR007/sell","buy":"RE0014/household/PR007/buy"}


func frame() -> Dictionary:
    return packed().merged(actors()).merged({"contracts":m.relay.snapshot(),"events":m.relay.history(),
        "receipts":m.core._purpose_book.reservations,"capacity":m.relay.capacity("RE0012"),
        "bg":m.background.cargo if m.background != null else {},"digest":digest()})


func play():
    var args = OS.get_cmdline_user_args()
    var audit: bool = not args.has("fast")
    var delay: bool = args.has("delay")
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    assert(m.ready() and m.relay != null and m.background.coefficient() == "0.025")
    out = FileAccess.open(args[0],FileAccess.WRITE)
    write({"initial":frame(),"master":m.core._metadata,"areas":m.areas,"settings":w._market_trial_options,
        "geo":JSON.stringify([w.cities,w.routes,w.city_ports,w._warehouse.definitions],"",true,true).sha256_text()})
    var offer = m.relay.quote(m,REQUEST)
    assert(offer.ok and m.relay.accept(m,offer))
    assert(not m.relay.accept(m,offer) and m.valid_funds(w._market_trial_funds()))
    write(frame())
    var end := 128 if delay else 126
    while w.day < end:
        var holds := [1] if delay and w.day+1 in [123,124] else []
        var start := Time.get_ticks_usec()
        var step = m.advance(false,"",audit,holds)
        var elapsed := Time.get_ticks_usec()-start
        assert(step.get("ok",false) and m.valid_funds(w._market_trial_funds()))
        var row := frame()
        if audit:
            for e in m.npc_events:
                e.erase("session")
            row.merge({"npc":m.npc_events,"arrivals":m.dispatch.arrivals,"flows":step.flows,
                "shipment":m.background.shipment,"received":m.background.arrival,"morning":opening(),
                "us":elapsed,"projection":step.projection_days})
        write(row)
    assert(m.relay.snapshot()[1].state == "delivered")
    write({"complete":true,"day":w.day,"rng":randi()})
    out.close()
    scene.free()
    print("relay OK ",end)
    quit()
