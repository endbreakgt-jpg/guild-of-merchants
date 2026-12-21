extends SceneTree
const Carrier = preload("res://scripts/mr5b_policy.gd")
const Position = preload("res://scripts/mr5b_position.gd")
const Guard = preload("res://scripts/mr5b_profit_policy.gd")
const Relay = preload("res://scripts/mr5b_relay.gd")
const Merchant = preload("res://scripts/mr5a_profit.gd")

func item(p, side):
    return {"pid":p,"side":side,"qty":1,"price":10,"issued":123,"purpose":"free","id":1,"registered":true}

func _initialize():
    var fees := []
    for n in 11:
        fees.append({"total":5.0,"days":1})
    var data = {"local":{"s":item("a","sell")},"neighbors":{"Y":{"rows":{"b":item("a","buy")},
        "observed":123,"gap":0,"core":true,"fares":fees}},"sizes":{"a":5,"b":5},
        "fresh":{"a":false,"b":false},"cap":10,"guard":true,"cash":20,"outer":false}
    var direct = Carrier.terms(1,5,1,10,10,100,100)
    assert(not Guard.direct([direct],5))
    assert(Carrier.choose(data).reason=="wait")
    data.local.t = item("b","sell")
    data.neighbors.Y.rows.c = item("b","buy")
    assert(Carrier.choose(data).cart.size()==2)
    var pos = Position.estimate(data,{"total":2,"days":1},"X","Y",123)
    var relay = Relay.terms("sell",4,5,6,7,[1,1],0.02)
    var guarded = Guard.quote("guard_v1","sell",relay,28,[4,6],[1,1],1)
    var profit = Merchant.candidate({"local":{"s":item("a","sell")},"cargo":{},"sizes":{"a":5},
        "used":0,"cash":50,"cap":5,"neighbors":{"Y":{"rows":{"b":{"side":"buy","pid":"a","price":20,"qty":1}},
        "tax":0.1,"back":2,"fares":[2,2,2,2,2,3],"days":1,"source":"visit","observed":123,"received":123}}},"Y")
    assert(guarded.ok and profit.cart.size()==1 and Carrier.terms(1,5,1,10,10,1,100).is_empty())
    print("ORACLE ",JSON.stringify([direct.reward,pos.reward,pos.net,relay.storage,guarded.costs,profit.score]))
    quit()
