extends SceneTree
const Config = preload("res://scripts/mr5b_infra_config.gd")
const Plan = preload("res://scripts/mr5b_infra_plan.gd")

func _initialize():
    var opt := "--mr5b2e1a5="
    assert(Config.mode([])=="legacy")
    for v in ["legacy","adjacent8","infra8"]:
        assert(Config.mode([opt+v])==v)
        assert(Config.mode([opt+v,opt+v])=="invalid")
    assert(Config.mode([opt+"legacy",opt+"adjacent8"])=="invalid")
    assert(Config.mode([opt+"bad"])=="invalid")
    var products := {}
    var reader := CsvLoader.new()
    for row in reader.load_csv_dicts("res://data/economy_v1/products.csv"):
        products[row.product_id] = {"size":int(row.carry_size)}
    var sizes := Config.goods(products)
    assert(sizes.size()==8 and sizes.PR073==10)
    var file := "user://infra_bad.csv"
    for content in ["pid\nBad\n","pid\nPR053\nPR053\n","pid\nPR081\n","product_id\nPR053\n"]:
        var f := FileAccess.open(file,FileAccess.WRITE)
        f.store_string(content)
        f.close()
        assert(Config.goods(products,file).is_empty())
    var roads := {}
    var ranks := {}
    for row in reader.load_csv_dicts("res://data/economy_v1/cities.csv"):
        ranks[row.city_id] = int(row.rank_candidate)
    for r in reader.load_csv_dicts("res://data/routes.csv"):
        roads[r.route_id] = {"a":r.from,"b":r.to,"days":int(r.days),"rank2":ranks[r.from]+ranks[r.to]}
    reader.free()
    var cap := Plan.charge({},roads,[])
    var total := 0
    for v in cap.values():
        total += v
    assert(cap.size()==30 and total==246 and cap.RT04==12 and cap.RT14==9 and cap.RT15==10)
    for i in 20:
        cap = Plan.charge(cap,roads,["RT04"])
    assert(cap.RT04==12 and cap.RT14==80)
    for i in 10:
        cap = Plan.charge(cap,roads,[])
    assert(cap.RT04==84)
    var p := Plan.new()
    p.refresh(roads,[])
    p.refresh(roads,[])
    assert(p.rebuilds==1 and p.paths.RE0001.RE0016.days==15)
    var path: Dictionary = p.paths.RE0014.RE0016
    assert(path.edges==["RT14","RT15"] and is_equal_approx(path.root_days*0.25,sqrt(2.0)*0.25))
    var graph := {"z":{"a":"a","b":"b","days":2},"x":{"a":"a","b":"c","days":1},
        "b":{"a":"a","b":"d","days":1},"y":{"a":"c","b":"b","days":1},"k":{"a":"d","b":"b","days":1}}
    p.refresh(graph,[])
    assert(p.paths.a.b.edges==["z"])
    p.refresh(graph,["z"])
    assert(p.paths.a.b.edges==["b","k"])
    graph.x.days = 3
    p.refresh(graph,["z","b"])
    assert(p.paths.a.b.days==4)
    p.refresh(graph,["z","x","b"])
    assert(not p.paths.has("a"))
    assert(Plan.score(6,7,0.5,21)==Plan.score(6,7,0.5,20))
    assert(Plan.age({"a":6},"a",{})==7 and Plan.age({"a":6},"a",{"a":1})==0 and Plan.age({},"a",{})==0)
    var a := {"path":path,"size":5,"buy":"b","sell":"s","buy_id":1,"sell_id":8,"need":7,
        "score":2.0,"payer":"p","ask":6.0,"fee":0.5,"bid":6.5}
    var b := a.duplicate()
    b.merge({"buy":"c","buy_id":2,"size":2},true)
    var c := a.duplicate()
    c.merge({"sell":"r","sell_id":9},true)
    for options in [[a,b,c],[c,b,a]]:
        var left := {"s":2,"r":4,"b":7,"c":7}
        var capacity := {"RT14":100}
        var chosen := Plan.allocate(options,capacity,left,{"p":19.5})
        assert(chosen.size()==3 and left.s==0 and left.r==3 and left.b==5 and left.c==6 and capacity.RT14==4)
    for pair in [[6.49,8,1],[6.5,6.49,1],[6.5,8,0]]:
        var o := a.duplicate()
        o.bid = pair[0]
        assert(Plan.allocate([o],{"RT14":80},{"b":7,"s":pair[2]},{"p":pair[1]}).is_empty())
    print("U1 PASS")
    quit()
