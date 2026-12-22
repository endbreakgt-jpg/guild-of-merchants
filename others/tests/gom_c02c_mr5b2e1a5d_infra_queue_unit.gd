extends SceneTree

const Rule = preload("res://scripts/mr5b_infra_queue.gd")
const Infra = preload("res://scripts/mr5b_infra.gd")
const Plan = preload("res://scripts/mr5b_infra_plan.gd")


class Market:
    var day := 119
    var cities := {"RE0016":{}}
    var city_private := {"RE0016":100.0}
    var limit := 5

    func get_market_external_stock(_c, _p):
        return {"registered":true,"purchase_limit":limit}

    func eligible(_c, _p, _role):
        return true


func planning():
    var w := Market.new()
    var plan := Plan.new()
    plan.refresh({"x":{"a":"RE0016","b":"RE0014","days":1}},[])
    var orders := {}
    var offers := {}
    for role in ["free","industry:RE0016:IRON","industry:RE0016:TIN"]:
        var city := "RE0016"
        var side := "buy"
        var price := 6.25
        if role=="free":
            city = "RE0014"
            side = "sell"
            price = 6.0
        var key := Plan.Book.key(city,role,"PR053",side)
        var id := orders.size()+1
        orders[key] = {"id":id,"pid":"PR053","side":side,"purpose":role,"city":city,
            "payer":Plan.F.private_account(city),"open_qty":4,"issued":119,"updated":119}
        offers[key] = {"order_id":id,"day":119,"quantity":4,"price":price}
    var m := {"w":w,"core":{"_purpose_book":{"open":orders},"_regional_offers":offers,"_purpose":w}}
    var sizes := {"PR053":5}
    var cap := {"x":160}
    var r := plan.plan(m,sizes,cap,{},{})
    assert(r.orders.size()==2 and r.orders[0].quantity==3 and r.orders[1].quantity==1 and cap.x==0)
    cap.x = 80
    assert(plan.plan(m,sizes,cap,{},{},{"x":true}).orders.is_empty() and cap.x==80)
    w.limit = 1
    assert(plan.plan(m,sizes,cap,{},{}).orders.size()==1 and cap.x==40)
    w.limit = 0
    assert(plan.plan(m,sizes,cap,{},{}).skipped.protection==1)
    w.limit = 4
    w.city_private.RE0016 = 6.24
    assert(plan.plan(m,sizes,cap,{},{}).skipped.funds==2)
    w.city_private.RE0016 = 100
    cap.x = 39
    assert(plan.plan(m,sizes,cap,{},{}).skipped.capacity==2)
    offers[orders.keys()[0]].price = 6.01
    assert(plan.plan(m,sizes,cap,{},{}).skipped.price==2)
    plan.paths.clear()
    assert(plan.plan(m,sizes,cap,{},{}).skipped.route==2)


func job(id, size, edge):
    return {"contract":1,"job_id":id,"state":"waiting","size":size,"wait_since":10,
        "path":{"edges":[edge],"days":1,"lengths":[1]},"index":0,"elapsed":0}


func event(day, ticks):
    return {"day":day,"ticks":ticks,"delayed":{},"resumed":[]}


func _initialize():
    var flag := Rule.FLAG+"="
    assert(Rule.mode([],"legacy")=="i2")
    for mode in ["i2","i3","i4","i5"]:
        assert(Rule.mode([flag+mode],"infra8")==mode)
        assert(Rule.mode([flag+mode,flag+mode],"infra8")=="invalid")
        for other in ["legacy","adjacent8"]:
            assert(Rule.mode([flag+mode],other)=="invalid")
    for bad in [Rule.FLAG,flag,flag+"i6",flag+"i3=1"]:
        assert(Rule.mode([bad],"infra8")=="invalid")
    var roads := {"x":{"rank2":8},"y":{"rank2":8}}
    assert(not Rule.valid(roads,{"bad":11},1))
    assert(Plan.charge({"x":111},roads,["x"],2).x==111)
    assert(Plan.charge({"x":111},roads,[],2).x==112)
    assert(Plan.charge({},roads,[],2).y==16)
    var b := Infra.new()
    b.preserve = true
    var q := {"2":job(2,4,"x"),"1":job(1,5,"x"),"3":job(3,4,"y")}
    var e = event(16,{"x":34,"y":32})
    assert(b.resume_waiting(q.duplicate(true),e).is_empty() and e.resumed==[2,3] and e.ticks.x==2)
    e = event(17,{"x":34,"y":32})
    assert(b.resume_waiting(q,e)=={"x":true} and e.resumed==[3] and e.ticks.x==34)
    assert(e.delayed=={"1":19,"2":19})
    e = event(18,Plan.charge(e.ticks,roads,[]))
    assert(b.resume_waiting(q,e)=={"x":true} and e.resumed==[1] and e.ticks.x==2)
    q["2"].wait_since = 18
    assert(b.resume_waiting(q,event(19,{"x":1})).is_empty())
    b.closed_edges = ["x"]
    assert(b.resume_waiting(q,event(25,{"x":30})).is_empty())
    b.closed_edges = []
    assert(b.resume_waiting(q,event(26,{"x":31}))=={"x":true})
    assert(b.resume_waiting(q,event(27,{"x":32})).is_empty())
    assert(b.resume_waiting({},event(28,{})).is_empty())
    planning()
    print("5d PASS")
    quit()
