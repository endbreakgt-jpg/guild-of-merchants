extends SceneTree

const Infra = preload("res://scripts/mr5b_infra.gd")


func _initialize():
    call_deferred("run")


func fixture(lengths: Array, quantities: Array):
    var bg := Infra.new()
    var orders := []
    for i in quantities.size():
        var d := 0
        for n in lengths.slice(0,i+1):
            d += n
        orders.append({"quantity":quantities[i],"payer":["city_private","buyer",""],"size":5,
            "src":"A","ask":6.0,"fee":0.25*sqrt(d),"path":{"days":d,"lengths":lengths.slice(0,i+1),
            "cities":["A","B","C","D"].slice(0,i+2),"edges":["x","y","z"].slice(0,i+1)}})
    var pending := {}
    var legs := []
    var issue := {"day":0,"jobs":[]}
    assert(Infra.issue(orders,1,issue,pending,legs))
    var paid := {}
    var passed := {}
    var delivered := 0
    var remaining := 0.0
    for j in issue.jobs:
        j.reserved_goods = j.goods
        j.freight = j.fee
        remaining += j.goods+j.fee
    assert(legs.size()==20)
    var total := remaining
    for day in range(1,12):
        legs.clear()
        var event := {"day":day,"edges":[],"jobs":[],"ticks":{"y":400,"z":400},"resumed":[],"delayed":{}}
        if day==1:
            bg.closed_edges = ["x","y"]
        else:
            bg.closed_edges = []
        Infra.unload(pending,event,legs)
        for edge in event.edges:
            passed[edge[1]] = passed.get(edge[1],0)+1
            var j: Dictionary = pending[str(edge[0])]
            assert(is_equal_approx(edge[4]*2,j.fee*j.path.lengths[j.index-1]/j.path.days))
            j.freight -= edge[4]+edge[5]
        for leg in legs:
            var city = leg[1][1]
            paid[city] = paid.get(city,0.0)+leg[2]
            remaining -= leg[2]
        for j in event.jobs:
            assert(absf(j.freight)<1e-9 and pending.erase(str(j.job_id)))
            delivered += 1
        if day==2:
            event.ticks.y = 80
        bg.resume_waiting(pending,event)
        if day==1:
            assert(event.resumed.is_empty() and event.delayed.size()==pending.size())
        if day==2:
            assert(event.resumed==[delivered+1,delivered+2] and event.delayed.size()==8-delivered)
        var held := 0.0
        for j in pending.values():
            held += j.reserved_goods+j.freight
            assert(j.eta>day)
        assert(delivered+pending.size()==10 and absf(remaining-held)<1e-8)
    assert(delivered==10 and passed.x==10)
    if quantities.size()==3:
        assert(passed.y==8 and passed.z==6)
    else:
        var part := 2.5*sqrt(2.0)/4
        assert(absf(total-60-4*part)<1e-8 and absf(paid.A-60-part)<1e-8)
        assert(absf(paid.B-2*part)<1e-8 and absf(paid.C-part)<1e-8)


func snapshot(m):
    var b = m.background
    return var_to_bytes([m.w.stock,m.w.price,m.w._market_trial_funds(),m.core._purpose_book,
        m.core._purpose.rows,m.core._regional_offers,b.cargo,b.ticks,b.ages,b.shipment,b.arrival,b.last_day,m.serial])


func run():
    fixture([1,1,2],[2,2,6])
    fixture([1,1],[0,10])
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    if OS.get_cmdline_user_args().has("--expect-reject"):
        assert(scene.startup_error=="invalid infrastructure configuration" and scene.market==null)
        scene.free()
        print("U2 PASS rejected")
        quit()
        return
    var m = scene.market
    var b = m.background
    assert(b is Infra)
    for i in 3:
        assert(m.advance(true,"",true).ok)
    var before = snapshot(m)
    for fault in ["finance","goods","receipt","forecast"]:
        assert(not b.process(m,false,fault) and before==snapshot(m))
    assert(m.advance(true,"",true).ok and not b.cargo.is_empty())
    before = snapshot(m)
    assert(not b.process(m,true) and before==snapshot(m))
    var pending = b.cargo.duplicate(true)
    var event := {"day":123,"jobs":[],"edges":[],"delayed":{},"resumed":[],"ticks":b.ticks.duplicate()}
    b.resume_waiting(pending,event)
    event.day = 124
    var legs := []
    Infra.unload(pending,event,legs)
    assert(not event.jobs.is_empty())
    for fault in ["finance","receipt","forecast"]:
        assert(b._prepare(m,event,pending,legs,true,fault,false).is_empty() and before==snapshot(m))
    var overdraw := legs.duplicate()
    overdraw.append(Infra.Finance.leg(Infra.Finance.private_account("RE0001"),
        Infra.Finance.private_account("RE0002"),1e9,"test"))
    assert(b._prepare(m,event,pending,overdraw,true,"",false).is_empty() and before==snapshot(m))
    var bad = event.duplicate(true)
    bad.jobs[0].buy_id += 1
    assert(b._prepare(m,bad,pending,legs,true,"",false).is_empty() and before==snapshot(m))
    assert(m.valid_funds(m.w._market_trial_funds()))
    assert(not m.w.save_to_slot(1) and m.w.get_slot_summary(1).status=="unsupported")
    b.closed_edges = ["RT06"]
    assert(m.advance(true,"",true).ok)
    assert(b.shipment.delayed.has("2") and b.cargo["2"].state=="waiting")
    assert(m.core._purpose_book.reservations["2"].eta==125)
    b.closed_edges = []
    assert(m.advance(true,"",true).ok)
    assert(2 in b.shipment.resumed and not b.cargo.has("2") and not m.core._purpose_book.reservations.has("2"))
    scene.free()
    print("U2 PASS")
    quit()
