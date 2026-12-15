extends "res://others/tests/gom_c02c_mr5b2a_relay_foundation_run.gd"

const Finance = preload("res://scripts/finance_system.gd")
const Warehouse = preload("res://scripts/warehouse_system.gd")
const Forecast = preload("res://scripts/purpose_order_forecast.gd")


func signature() -> String:
    return JSON.stringify(frame(),"",true,true).sha256_text()


func checks(scene):
    var r = m.relay
    var arg := "--mr5b2a=relay_v1"
    for args in [[arg,arg],["--mr5b2a"],["--mr5b2a=x"]]:
        assert(scene._relay(PackedStringArray(args),"","") == "invalid")
    assert(scene._relay([arg],"rt01_v1","") == "invalid")
    assert(scene._relay([arg],"","ale_v1") == "invalid")
    assert(not r.configure(w) and not w.save_to_slot(1))
    var row := {"city_id":"RE0001","capacity":"10","rate":"0.02"}
    assert(not Warehouse.master([row,row],w.cities).ok)
    for bad in [{"city_id":"bad"},{"capacity":"1.2"},{"capacity":"-1"},{"rate":"-1"},{"rate":"inf"}]:
        assert(not Warehouse.master([row.merged(bad,true)],w.cities).ok)
    assert(r.capacity("RE0002").free == 600 and r.capacity("RE0019").free == 0)
    var route := ["RE0009","RE0008","RE0006","RE0002","RE0001","RE0003"]
    for i in 5:
        var fare = m.route(route[i],route[i+1],30,"NPC03" if i < 3 else "NPC01")
        assert(fare.days == [1,2,1,2,1][i])
    assert(w.products.PR007.size == 3 and w.products.PR007.decay_review == "-")
    assert(not r.terms("buy",10,3,17.593,19.8,[4,3],0.02).ok)
    var sale = r.terms("sell",10,3,17.593,19.8,[4,3],0.02)
    assert(sale.ok and sale.costs == 61.5)
    assert(r.terms("buy",10,3,10.0,16.15,[4,3],0.02).ok)
    var original := signature()
    for bad in [{"first":"NPC09"},{"first":"NPC01"},{"second":"NPC02"},{"quantity":0},{"quantity":1.5},
            {"quantity":11},{"origin":"buy"},{"origin":"bad"},{"hub":"RE0019"},{"buy":"bad"},
            {"path":["RE0009","RE0010","RE0012","RE0010","RE0014"]},
            {"path":["RE0009","RE0012","RE0014"]}]:
        assert(not r.quote(m,REQUEST.merged(bad,true)).ok)
    var offer = r.quote(m,REQUEST)
    for field in ["serial","buy_id","sell_id","ask","bid","quantity","buy_day"]:
        var invalid = offer.duplicate(true)
        invalid[field] += 1
        assert(not r.accept(m,invalid))
    for fault in ["receipt","goods","finance","forecast","commit"]:
        assert(not r.accept(m,offer,fault) and signature() == original)
    assert(r.accept(m,offer) and not r.accept(m,offer))
    var copy = r.snapshot()
    copy[1].cash.goods = -1
    assert(r.snapshot()[1].cash.goods == 18 and m.used("NPC03")==3)
    assert(Finance.available(w,["escrow","mr5b2a:1","bad"]) < 0)
    var receipt = m.core._purpose_book.reservations["1"]
    receipt.remaining += 1
    assert(not m.valid_funds(w._market_trial_funds()))
    receipt.remaining -= 1
    assert(m.valid_funds(w._market_trial_funds()))


func transfer(src: String, dst: String, amount: float):
    var leg := Finance.leg(Finance.private_account(src),Finance.private_account(dst),amount,"fixture")
    var result := Finance._prepare_settlement(w,[leg],{},false,false,true)
    assert(result.ok)
    m._settle(result.writes)


func compare():
    var local := {"purpose":m.core._purpose.fork()}
    var full := {"purpose":m.core._purpose.fork()}
    var q := {"city":"RE0014","affected":["RE0009","RE0014"]}
    assert(m._replan(local,q) and m._replan(full,q,true))
    for key in ["book","external","offers","closed"]:
        assert(local[key] == full[key],key)
    assert(local.purpose.rows == full.purpose.rows)


# Artificial failure and liquidity fixture. No autonomous actions or fabricated sales.
func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    assert(scene._relay(["--mr5b2a=relay_v1"],"","")=="invalid")
    scene.competition = "carrier_v1"
    scene.render = false
    root.add_child(scene)
    m = scene.market
    w = scene.world
    checks(scene)
    var r = m.relay
    compare()
    var before = r.snapshot()[1]
    var saved = 0.0
    for i in 15:
        var day = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
        assert(day.ok)
        w._adopt_market_day(day)
        m._freeze()
        var p = r.snapshot()[1]
        var sig := signature()
        if p.state == "moving" and p.until == w.day:
            assert(not r._arrival(m,p.duplicate(true),"finance") and sig==signature())
            assert(r._arrival(m,p.duplicate(true),""))
            assert(not r._arrival(m,p.duplicate(true),""))
        elif p.state == "stored":
            if w.day==130:
                saved = w.city_private.RE0009-0.02
                transfer("RE0009","RE0001",saved)
            if w.day==131:
                transfer("RE0001","RE0009",saved)
            sig = signature()
            assert(not r._rent(m,p.duplicate(true),"finance") and sig==signature())
            assert(r._rent(m,p.duplicate(true),""))
            assert(not r._rent(m,p.duplicate(true),""))
        p = r.snapshot()[1]
        if p.state in ["stored","stopped"]:
            if w.day == 121:
                m._adj = w.adj.duplicate(true)
                m._adj.RE0010.erase("RE0012")
            sig = signature()
            assert(not r._departure(m,p.duplicate(true),false,"finance") and sig==signature())
            assert(r._departure(m,p.duplicate(true),w.day>=124 and w.day<130,""))
            if w.day==121:
                assert(r.snapshot()[1].wait == "route" and m.used("NPC03")==3)
                m._adj = w.adj
            if w.day==130:
                var debt = r.snapshot()[1]
                assert(debt.wait=="arrears" and absf(debt.arrears[0].due-0.04)<1e-7)
                assert(debt.cash.goods==18 and debt.cash.second==5.25 and r.capacity("RE0012").used==3)
            if w.day==131:
                var picked = r.snapshot()[1]
                assert(picked.arrears.is_empty() and absf(picked.extra_paid-0.12)<1e-7 and picked.eta==134)
            var receipts = Forecast._receipts(m.core._purpose_book.reservations.values(),w.day,90,{"household":{}})
            assert(receipts.household.unknown == int(r.snapshot()[1].eta == null))
            compare()
        assert(m.valid_funds(w._market_trial_funds()))
    assert(r.snapshot()[1].state=="delivered" and not r._departure(m,before,false,""))
    assert(m.core._purpose_book.reservations.is_empty())
    print("fixtures OK ",w.day," ",randi())
    scene.free()
    quit()
