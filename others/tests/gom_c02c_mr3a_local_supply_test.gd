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
    _cycles()
    _chain()
    _small()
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


func _cycles():
    var model := {"maintenance": {"m": {"city_id": "c", "placement": "b", "product_id": "tool",
        "period": 2, "quantity": 1.0}}, "recipes": {}, "base": {"b": {"city_id": "c",
        "supplements": {"fuel": 1.0}, "outputs": {"food": 10.0}, "self_supply": 0.6}}}
    var demand := {}
    D._add(demand, "c", "food", "household", 3, 0, "household", 8)
    D._add(demand, "c", "fuel", "industry:b", 1, 0, "supplement", 1)
    D._add(demand, "c", "tool", "industry:b", 0, 2, "maintenance_due", 1)
    for fuel in [0, 3]:
        var sim := Local.new()
        var term := {"lead": 1, "window": 2, "fresh": false, "open": {}}
        var stock := {"fuel": {"free": fuel}}
        assert(sim.configure("c", model, {"m": {"next_due_day": 121, "cycle_started": true,
            "cycle_fulfilled": 1.0}}, demand.c, stock, {"food": "H", "fuel": "I", "tool": "I"}, {}, 119,
            {"fuel": term, "food": term, "tool": term}, true))
        sim.advance(3)
        assert(sim.pools.food.supply == (12 if fuel == 0 else 20))
        var rows := sim.project(119, demand.c, {"fuel": term, "food": term, "tool": term}, stock)
        assert(rows.tool["industry:b"].requested == 1)
        assert(rows.food.household.raw == (12 if fuel == 0 else 4))
        assert(rows.food.household.qty == (12 if fuel == 0 else 0))


func _chain():
    var model := {"maintenance": {}, "base": {}, "recipes": {
        "mill": {"city_id": "c", "placement": "m", "product_id": "flour", "nominal": 1, "inputs": {"g": 1, "w": 1}},
        "bake": {"city_id": "c", "placement": "b", "product_id": "bread", "nominal": 1, "inputs": {"flour": 1}}}}
    var demand := {}
    var terms := {}
    var ranks := {}
    for pid in ["g", "w", "flour", "bread"]:
        terms[pid] = {"lead": 1, "window": 1}
        ranks[pid] = "IH"
        if pid != "bread":
            D._add(demand, "c", pid, "industry:b" if pid == "flour" else "industry:m", 2, 0, "processing", 1)
    D._add(demand, "c", "bread", "household", 3, 0, "household", 1)
    var sim := Local.new()
    assert(sim.configure("c", model, {}, demand.c, {"g": {"free": 2}, "w": {"free": 0.5, "assigned": {"household": 5}}},
        ranks, {}, 119, terms, true))
    sim.advance(2)
    assert(sim.pools.g.held == 2 and sim.pools.flour.supply == 0.5)
    assert(sim.pools.bread.buyers.household.log == [[1, 3, 1.0, 0.0], [2, 3, 1.0, 0.5]])


func _small():
    var demand := {}
    for buyer in ["industry:a", "industry:b", "public"]:
        D._add(demand, "c", "x", buyer, 4, 0, "service", 0.125)
    var sim := Local.new()
    var stock := {"x": {"free": 0.25, "handoff": 0, "protected": 0.25}}
    var terms := {"x": {"lead": 1, "window": 1, "fresh": false, "open": {}}}
    assert(sim.configure("c", {"maintenance": {}, "base": {}, "recipes": {}}, {}, demand.c, stock,
        {"x": "IP"}, {}, 119, terms, true))
    sim.advance(2)
    sim.protect(stock)
    var rows := sim.project(119, demand.c, terms, stock)
    assert(sim.elapsed == 90 and sim.pools.x.held == 0.25 and rows.x.public.small_lot)
    assert(rows.x.public.free == 0 and rows.x["industry:b"].free == 0.125)
