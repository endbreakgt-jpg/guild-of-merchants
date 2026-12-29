extends "res://others/tests/gom_c02c_d1_market_run.gd"

const Regional := preload("res://scripts/regional_price.gd")


func run() -> void:
    assert(OS.has_environment("XDG_DATA_HOME"))
    seed(40401)
    _finite_allocation()
    _actual_world()
    print("MR-3 A03 regional structure OK")
    quit()


func _finite_allocation() -> void:
    var model := Regional.new()
    var cities := {}
    for city in ["a", "b", "c", "d", "e"]:
        cities[city] = {"rank": 5, "province": "p"}
    var roads := [
        {"route_id": "ac", "from": "a", "to": "c", "days": 1, "toll": 0.0},
        {"route_id": "bc", "from": "b", "to": "c", "days": 4, "toll": 0.0},
        {"route_id": "cd", "from": "c", "to": "d", "days": 1, "toll": 0.0}]
    var products := {"p": {"base": 10.0, "size": 5, "decay_review": "H"}}
    var nominal := {}
    for city in cities:
        nominal[city] = {"p": {"s": 0.0, "h": 0.0, "i": 0.0, "b": 0.0, "p": 0.0}}
    nominal.a.p.merge({"s": 4.0, "h": 3.0}, true)
    nominal.b.p.s = 7.0
    nominal.c.p.h = 8.0
    nominal.d.p.h = 2.0
    nominal.e.p.h = 1.0
    assert(model.configure(cities, roads, Regional.Routes.DEFAULT_COSTS, products, nominal))
    var row := model.row("c", "p")
    assert(row.sources.size() == 2 and row.sources[0].origin == "a" and row.sources[0].quantity == 1)
    assert(row.sources[1].origin == "b" and row.sources[1].quantity == 7 and row.sources[1].freshness_review)
    assert(row.coverage == 1.0 and row.remaining_need == 0.0)
    assert(is_equal_approx(row.regional, (row.sources[0].price + 7.0 * row.sources[1].price) / 8.0))
    assert(model.row("a", "p").regional == 10.0 and model.row("a", "p").remaining_supply == 0.0)
    assert(model.row("d", "p").reason == "supply_allocated_elsewhere")
    assert(model.row("e", "p").reason == "unreachable" and model.row("e", "p").regional == null)
    assert(model.row("e", "p").reference == 10.0 and model.row("e", "p").reference_fallback)
    var original := model.fingerprint()
    nominal.b.p.s = 5.0
    assert(model.configure(cities, roads, Regional.Routes.DEFAULT_COSTS, products, nominal))
    assert(model.fingerprint() != original and model.row("c", "p").coverage == 0.75)
    assert(model.row("c", "p").reason == "partially_allocated")
    assert(model.configure(cities, roads, Regional.Routes.DEFAULT_COSTS, products, nominal, ["bc"]))
    assert(model.row("c", "p").coverage == 0.125)
    nominal.a.p.s = 3.0
    nominal.b.p.s = 0.0
    assert(model.configure(cities, roads, Regional.Routes.DEFAULT_COSTS, products, nominal))
    assert(model.row("c", "p").reason == "no_structural_supply")
    assert(model.row("b", "p").reason == "inactive")
    nominal.b.p.s = 8.0
    products.p.size = 31
    assert(model.configure(cities, roads, Regional.Routes.DEFAULT_COSTS, products, nominal))
    assert(model.row("c", "p").reason == "capacity_unsupported")
    products.p.size = INF
    assert(not model.configure(cities, roads, Regional.Routes.DEFAULT_COSTS, products, nominal))
    assert(model.row("c", "p").reason == "capacity_unsupported")

    # Both buyers have the same rank and one edge from the supply at a.
    products.p.size = 5
    nominal.b.p.s = 0.0
    nominal.a.p.s = 4.0
    roads.append({"route_id": "ad", "from": "a", "to": "d", "days": 1, "toll": 0.0})
    roads.reverse()
    assert(model.configure(cities, roads, Regional.Routes.DEFAULT_COSTS, products, nominal))
    assert(model.row("c", "p").allocated == 1.0 and model.row("d", "p").allocated == 0.0)


func _actual_world() -> void:
    var world := make_world({"start_day": START, "price_policy": "local_v1",
        "market_reconstruction_mode": "purpose_orders_v1"})
    var model := Regional.new()
    assert(model.configure(world.cities, world.routes, Regional.Routes.DEFAULT_COSTS,
        world.products, world.get_market_trial_nominal()))
    var rows := model.structure()
    assert(rows.size() == 24 and rows.RE0003.size() == 82)
    assert(is_equal_approx(rows.RE0005.PR006.regional, 19.84133))
    assert(is_equal_approx(rows.RE0003.PR003.regional, 10.61073))
    assert(is_equal_approx(rows.RE0007.PR073.regional, 29.289805269186708))
    var counts := {}
    for city in rows:
        for pid in rows[city]:
            var reason: String = rows[city][pid].reason
            counts[reason] = counts.get(reason, 0) + 1
    assert(counts.local == 199 and counts.allocated == 1065 and counts.partially_allocated == 6 and counts.inactive == 491)
    assert(counts.no_structural_supply + counts.get("unreachable", 0) + counts.get("supply_allocated_elsewhere", 0) == 207)
    var registered := model.market_references(world.stock)
    for city in world.stock:
        assert(registered[city].keys() == world.stock[city].keys())
    rows.RE0003.PR003.reference = 0.0
    assert(model.row("RE0003", "PR003").reference > 0.0)
    world.free()
