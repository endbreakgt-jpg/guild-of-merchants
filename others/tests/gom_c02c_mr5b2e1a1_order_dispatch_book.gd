extends SceneTree
const Book95 = preload("res://scripts/purpose_order_book.gd")
const Stock95 = preload("res://scripts/purpose_stock.gd")
const Forecast95 = preload("res://scripts/purpose_order_forecast.gd")

func project95(qty, arrivals, fresh):
    var buyers := {"household":[{"qty":qty,"reason":"test","offset":0,"stage":3}]}
    return Forecast95.project(buyers,"H",{},[0.0,0.0],arrivals,120,1,1,fresh,{}).household

func _initialize():
    var roads := Forecast95.new()
    roads.distances = {"s":{"c":1}}
    var stock := Stock95.new()
    stock.priority = {"p":"H"}
    stock.rows = {"s":{"p":{"free":4.0,"protected":0.0,"handoff":0.0,"assigned":{}}}}
    var key := Book95.key("c","household","p","buy")
    var intents := {key:{"city":"c","purpose":"household","pid":"p","side":"buy","open_qty":4,"payer":[]}}
    var book: Dictionary = Book95.evaluate(Book95.empty(119),120,intents).book
    var part := Book95.reserve_candidate(book,key,"s",2,121,122,stock,roads,4)
    assert(part.open[key].open_qty==2 and book.open[key].open_qty==4)
    var complete := Book95.reserve_candidate(part,key,"s",2,121,122,stock,roads,4)
    assert(not complete.open.has(key) and complete.reservations.size()==2)
    var next: Dictionary = Book95.evaluate(part,121,intents).book
    assert(next.open[key].id==book.open[key].id and next.open[key].reserved==2)
    assert(Book95.release_candidate(next,"1",true).is_empty())
    next.day = 123
    assert(Book95.release_candidate(next,"1",true).reservations["1"].state=="expired")
    var r := {"purpose":"household","remaining":1,"eta":120}
    assert(project95(1.0,[r],true).deficit==1)
    r.eta = 121
    assert(project95(1.0,[r],true).lead_deficit==1 and project95(1.0,[r],true).deficit==1)
    r.eta = 122
    assert(project95(1.0,[r],true).deficit==2)
    r.eta = 125
    assert(project95(1.0,[r],true).qty==2)
    assert(project95(0.1,[],false).small_lot and project95(0.1,[],true).qty==0)
    dispatch95()
    print("BOOK PASS")
    quit()


func dispatch95():
    var policy = preload("res://scripts/mr5b_policy.gd")
    var fares := []
    for i in 11:
        fares.append({"days":1,"total":4.0+i*0.05})
    var a := {"side":"sell","registered":true,"purpose":"free","pid":"a","price":8.0,"qty":2,"id":1,"issued":120}
    var b := a.duplicate()
    b.pid = "b"
    b.id = 2
    var x := {"side":"buy","purpose":"household","pid":"a","price":20.0,"qty":1,"id":3,"issued":120}
    var y := x.duplicate()
    y.pid = "b"
    y.id = 4
    var near := {"fares":fares,"rows":{"k":x,"l":y},"gap":0,"observed":120,"core":true}
    var far := near.duplicate(true)
    far.rows.k.qty = 2
    var data := {"guard":true,"local":{"a":a,"b":b},"cash":100.0,"cap":10,"sizes":{"a":2,"b":2},
        "neighbors":{"near":near,"far":far},"fresh":{"a":false,"b":false},"outer":false}
    var result = policy.choose(data)
    assert(result.dest=="far" and result.alternatives[0].dest=="near")
    data.neighbors.erase("far")
    assert(policy.choose(data).cart.size()==2)
    data.local.erase("a")
    assert(policy.choose(data).excluded.loss==1)
    data.local.erase("b")
    assert(not policy.choose(data).has("dest"))
    print("DISPATCH PASS")
