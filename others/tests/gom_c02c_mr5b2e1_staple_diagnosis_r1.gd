extends SceneTree

const Factory = preload("res://scripts/production_system.gd")
const Stock = preload("res://scripts/purpose_stock.gd")
const House = preload("res://scripts/household_demand_system.gd")
const Direct = preload("res://scripts/mr5b_policy.gd")
const Relay = preload("res://scripts/mr5b_relay.gd")
const Guard = preload("res://scripts/mr5b_profit_policy.gd")
const Prices = preload("res://scripts/regional_price_offers.gd")


func factory_case(tool: float, raw: float, target: float, output: float):
    var plant := Factory.new()
    plant._model = {"placements":["mill"],
        "maintenance":{"fix":{"placement":"mill","city_id":"c","product_id":"tool","period":30,"daily":1.0/30}},
        "recipes":{"flour":{"nominal":10.0,"inputs":{"wheat":1.0},"placement":"mill",
            "share_pct":100,"city_id":"c","product_id":"flour"}}}
    var due := {"fix":{"next_due_day":120,"cycle_started":false,"cycle_required":1.0,"cycle_fulfilled":0.0}}
    var ledger := Factory.Ledger.new({"c":{"tool":tool,"wheat":raw,"flour":0.0}})
    var report := {"maintenance":{},"equipment":{},"recipes":{}}
    assert(plant._maintain(120,due,ledger,report)=="")
    assert(plant._produce_processing(ledger,report))
    var line: Dictionary = report.recipes.flour
    assert(line.desired==target and line.output==output)
    assert(report.maintenance.fix.unmet==1-tool and line.inputs.wheat.unmet==target-output)
    print("factory ",[tool,raw,target,output])


func consumption(priority: String, cap: float, expected: float, sub: float):
    var s := Stock.new()
    s.priority = {"b":priority}
    s.rows = {"c":{"b":{"free":10.0,"assigned":{},"handoff":0.0}}}
    assert(s.allocate([Stock.claim(3,"c","b","household",10),Stock.claim(3,"c","b","public",6)],3))
    var permitted := s.available("c","b","household",true)
    assert(permitted==expected and permitted+s.available("c","b","public")==10)
    var ledger := House.Ledger.new({"c":{"a":0.0,"b":permitted}})
    var item := {"fulfillment_per_unit":1.0,"initial_flow":"A","quality_tier":0}
    var group := {"group_id":"g","products":{"a":item,"b":item},"policy":{"substitute_cap":cap}}
    var plan := {"shares":{"a":0.8,"b":0.2}}
    var events: Array[Dictionary] = []
    var result := House.new()._consume("c:g","c",group,{"low":plan,"mid":plan,"high":plan},
        {"low":10.0,"mid":0.0,"high":0.0},ledger,"current",events)
    assert(result.low.normal==2 and result.low.substituted==sub and result.low.unmet==8-sub)
    assert(ledger.available("c","b")==permitted-2-sub)
    print("consume ",[priority,cap,permitted,sub,result.low.unmet])


func direct_case(bid: float, cash: float, stock: int, fare: float, large := false) -> Array:
    var jobs := []
    var seller := 4.0
    if large:
        seller = 5.0
    var quantities := []
    for ask in [10.0,8.0]:
        var size := 1
        if large and ask==10.0:
            size = 2
        var term := Direct.terms(mini(2,stock),size,2,ask,bid,cash,seller,1,1)
        if term.is_empty():
            quantities.append(0)
            continue
        cash -= term.goods
        if term.origin=="buy":
            cash -= term.reward
        else:
            seller -= term.reward
        stock -= term.quantity
        quantities.append(term.quantity)
        jobs.append(term)
    assert(cash>=0 and seller>=0 and stock>=0)
    return [Guard.direct(jobs,fare),quantities,cash,seller]


func relay_case(bid: float, rear: float, cash: float) -> int:
    for n in [2,1]:
        var terms := Relay.terms("buy",n,2,10,bid,[2,2],0.1)
        if not terms.ok:
            continue
        var q := Guard.quote("guard_v1","buy",terms,bid*n,[4.0,rear],[2,2],3)
        if q.ok and q.goods+q.costs<=cash:
            return n
    return 0


func _initialize():
    factory_case(0,10,5,5)
    factory_case(1,3,10,3)
    factory_case(0,3,5,3)
    consumption("PH",1,4,2)
    consumption("HP",0.25,10,2)
    consumption("HP",1,10,8)
    var rows := []
    for mult in [1.10,1.25,1.50,2.00,2.50]:
        var observed: float = 10*(1+(mult-1)*Prices.urgency(1,1))
        var live: float = 12*(1+(mult-1)*Prices.urgency(1,2))
        var bid := minf(observed,live)
        rows.append([bid,direct_case(bid,40,4,7.9),direct_case(bid,40,4,8.75,true),direct_case(bid,40,4,8.4,true),direct_case(bid,100,3,7.4),
            relay_case(bid,5,40),relay_case(bid,5.5,40),relay_case(bid,4,20)])
    print("PANEL ",JSON.stringify(rows,"",true,true))
    print("R1 PASS")
    quit()
