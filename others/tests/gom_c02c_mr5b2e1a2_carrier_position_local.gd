extends "res://others/tests/gom_c02c_mr5b2b_relay_autonomy_run.gd"
const P = preload("res://scripts/mr5b_position.gd")
const B = preload("res://scripts/mr5b_position_start.gd")


func item(p, side, n, price):
    var use := "free"
    if side == "buy":
        use = "household"
    return {"pid":p,"side":side,"qty":n,"price":price,"issued":100,"purpose":use,"id":17,"registered":true}


func fixed(empty, cost, days, units, cash, mixed := false):
    var sell := {"s":item("p","sell",units,10)}
    var buy := {"b":item("p","buy",units,60)}
    var fares := []
    for n in range(units+1):
        fares.append({"total":cost,"days":days})
    if mixed:
        sell.s.qty = 12
        sell.t = item("q","sell",5,10)
        buy.c = item("q","buy",5,60)
        buy.d = buy.b.duplicate()
        buy.d.purpose = "industry:test"
    var report := {"observed":110,"fares":fares,"rows":buy,"gap":0,"core":false}
    return P.estimate({"local":sell,"neighbors":{"Z":report},"cap":units,"cash":cash-empty,
        "sizes":{"p":1,"q":2},"fresh":{"p":false,"q":false},"guard":true,"outer":false},
        {"days":1,"total":empty},"Y","Z",110)


func cases():
    var a = fixed(4,6,4,12,10)
    var b = fixed(2,4,2,18,6)
    assert(a.reward==15 and a.net==5 and a.days==5 and b.reward==12 and b.net==6 and b.days==3)
    assert(P.better(b,a))
    assert(fixed(6,6,2,18,12).excluded.has("loss"))
    assert(fixed(7,6,2,18,13).excluded.has("loss"))
    assert(fixed(2,4,2,18,5).excluded.has("cash"))
    var mixed = fixed(2,2+1+0.05*20,2,21,100,true)
    # 12 p plus four size-two q. One slot unused.
    assert(mixed.cart.size()==2 and mixed.cart[0].quantity==12 and mixed.cart[1].quantity==4 and mixed.reward==16 and mixed.net==10)
    for source in ["local","weekly","visit"]:
        var r := {"source":source,"observed":100,"received":107}
        assert(P.usable(r,107,113) and not P.usable(r,107,114) and not P.usable(r,106,108))
    var c := {"net":2,"days":1,"observed":100,"options":1,"y":"B","z":"C"}
    for key in ["observed","options","y","z"]:
        var d := c.duplicate()
        d[key] = {"observed":101,"options":2,"y":"A","z":"B"}[key]
        for pair in [[c,d],[d,c]]:
            pair.sort_custom(P.better)
            assert(pair[0]==d)
    var zero := {"s":0,"h":0,"i":0,"b":0,"p":0}
    var geo := {"RE0001":[],"A":[]}
    var table := {"RE0001":{"p":zero},"A":{"p":zero}}
    var test := B.select_starts({"NPC03":{"RE0001":1},"NPC01":{"A":1,"RE0001":0}},geo,table)
    assert(test.starts.NPC01=="RE0001" and test.scores.NPC03.duplicate_core_exhausted)
    print("ranking, expiry, zero and duplicate PASS")


func entry():
    return {"actor":"NPC01","intel":{},"rejected":[],"reduced":[],"no_buyer":false}


func play():
    cases()
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    var id := "NPC01"
    var a = m._actor(id)
    m._npc_phase = true
    m.active_id = id
    m._turns = {id:"active"}
    var reader = m.npc_intel[id]
    var y := "RE0002"
    var z := "RE0004"
    var pid := "PR002"
    var report := {"observed_day":118,"rows":{"sell":item(pid,"sell",30,10)}}
    reader._visits[y] = report
    reader._visits[z] = {"observed_day":118,"rows":{"buy":item(pid,"buy",30,50)}}
    m._visit(id)
    var before = reader.history().duplicate(true)
    var balance = w._market_trial_funds().duplicate(true)
    var book = m.core._purpose_book.duplicate(true)
    var data = m.dispatch.payload(m,id)
    assert(not data.sizes.has(pid))
    seed(40401)
    var expected := randi()
    seed(40401)
    var result = P.evaluate(m,id,data)
    print("staged ",result)
    assert(result.best.y==y and result.best.z==z and result.missing>0 and result.known>0)
    assert(before==reader.history() and book==m.core._purpose_book and randi()==expected)
    var remote = w.city_private[z]
    w.city_private[z] = 0
    m.npc_intel.NPC03._visits[z] = report
    assert(P.evaluate(m,id,data)==result)
    var keys = data.neighbors.keys()
    keys.reverse()
    var reversed := {}
    for city in keys:
        reversed[city] = data.neighbors[city]
    data.neighbors = reversed
    assert(P.evaluate(m,id,data)==result)
    w.city_private[z] = remote
    assert(not m.dispatch.act(m,id,entry(),"finance"))
    assert(not a.enroute and a.cash==200 and w._market_trial_funds()==balance and m.npc_events.is_empty())
    var decision = entry()
    assert(m.dispatch.act(m,id,decision))
    assert(decision.reason=="reposition" and a.dest==y and a.carrier_job.jobs.is_empty())
    assert(book==m.core._purpose_book and a.cargo.is_empty() and a.cash==200-result.best.empty.total)
    var transit = entry()
    assert(m.dispatch.act(m,id,transit) and transit.reason=="transit" and not transit.has("position"))
    assert(m.npc_events.size()==1)
    reader._visits[z].rows.clear()
    while w.day<a.arrival_day:
        var step = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
        assert(step.ok)
        w._adopt_market_day(step)
        m._freeze()
    assert(m.dispatch.deliver(m,a) and a.city==y)
    var again = entry()
    assert(m.dispatch.act(m,id,again))
    assert(again.get("plan",{}).get("cart",[]).is_empty())
    print("arrival ",again.reason," PASS")
    scene.free()
    quit()
