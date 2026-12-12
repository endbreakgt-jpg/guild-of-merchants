extends SceneTree
const Local = preload("res://scripts/local_supply.gd")
const D = Local.D


func simulation(raw: float, basic: float, second := false, receipts := [], days := 2):
    var model := {"base": {}, "maintenance": {}, "recipes": {}}
    var demand := {}
    D._add(demand, "c", "food", "household", 3, 0, "household", 8)
    if basic > 0:
        model.base.farm = {"city_id": "c", "outputs": {"grain": basic}, "supplements": {}, "self_supply": 1.0}
    for id in (["mill", "mill2"] if second else ["mill"]):
        model.recipes[id] = {"city_id": "c", "placement": "x", "inputs": {"grain": 1}, "nominal": 10, "product_id": "food"}
        D._add(demand, "c", "grain", "industry:x", 2, 0, "processing", 10)
    var sim := Local.new()
    var term := {"lead": 1, "window": days - 1}
    assert(sim.configure("c", model, {}, demand.c, {"grain": {"free": raw + 1, "handoff": 1}},
        {"food": "", "grain": ""}, {"grain": receipts}, 119, {"food": term, "grain": term}, true))
    sim.advance(days)
    return sim


func _initialize():
    _orders()
    for n in [0, 5, 10]:
        var sim = simulation(n, 0)
        assert(sim.pools.food.supply == n and sim.pools.food.buyers.household.local == n)
        assert(sim.pools.food.buyers.household.log[0][3] == mini(8, n))
    assert(simulation(1, 0, true).pools.food.supply == 1)
    assert(simulation(0, 6).pools.food.supply == 12)
    assert(simulation(0, 10).pools.food.buyers.household.local == 16)
    var arrivals := []
    for eta in [null, 118, 120, 123]:
        arrivals.append({"eta": eta, "purpose": "industry:x", "remaining": 5})
    var test = simulation(0, 0, false, arrivals)
    assert(test.pools.food.supply == 5 and test.pools.food.buyers.household.log[0][3] == 0)
    print("local physical OK")
    quit()


func _orders():
    var demand := {}
    D._add(demand, "c", "x", "household", 3, 0, "household", 2)
    var terms := {"x": {"lead": 5, "window": 5, "open": {}, "fresh": false}}
    for n in [10, 30]:
        var sim := Local.new()
        var market := {"x": {"free": n, "protected": 2, "handoff": 0}}
        assert(sim.configure("c", {"maintenance": {}, "base": {}, "recipes": {}}, {}, demand.c,
            market, {"x": "H"}, {}, 119, terms, true))
        sim.advance(sim.horizon)
        sim.protect(market)
        assert(market.x.protected == mini(n, 20))
        var row: Dictionary = sim.project(119, demand.c, terms, market).x.household
        assert(row.qty == maxi(0, 20 - n))
    assert(D.suppression(15, 1, 10) == 0.5)
