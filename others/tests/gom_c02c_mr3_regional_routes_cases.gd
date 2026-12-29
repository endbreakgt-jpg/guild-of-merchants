extends "res://others/tests/gom_c02c_d1_market_run.gd"

const Routes := preload("res://scripts/regional_price_routes.gd")


func run() -> void:
    assert(OS.has_environment("XDG_DATA_HOME"))
    seed(40401)
    _actual_world()
    _paths()
    print("MR-3 A02 regional routes OK")
    quit()


func _actual_world() -> void:
    var world := make_world({"start_day": START, "price_policy": "local_v1",
        "market_reconstruction_mode": "purpose_orders_v1"})
    var runtime := {}
    for cid in world.cities:
        runtime[cid] = {"rank": world.cities[cid].rank, "province": world.cities[cid].province}
    var model := Routes.new()
    assert(model.configure(runtime, world.routes, Routes.DEFAULT_COSTS))
    assert(world._travel_tax_multiplier_for_city("RE0003") == 1.0)
    for road in world.routes:
        for city in [road.from, road.to]:
            for cap in [0, 15, 30, 40]:
                var legacy := world._calc_edge_travel_cost(city, road.to if city == road.from else road.from, cap)
                var revised := model.edge_cost(road.route_id, city, cap)
                for field in ["days", "travel", "tax", "toll", "total", "rank_mult", "tax_mult"]:
                    assert(is_equal_approx(legacy[field], revised[field]), str([road, city, cap, field]))
                assert(is_equal_approx(model.sale_tax(revised.dest), world.get_trade_tax_rate(revised.dest)))
    assert(model.configure(world.cities, world.routes, Routes.DEFAULT_COSTS))
    var standard := model.procure("RE0003", "RE0005", 9.0, 4.0)
    assert(is_equal_approx(standard.price, 12.475372279495991))
    assert(is_equal_approx(standard.freight, 2.5655555555555556))
    assert(is_equal_approx(standard.price * (1.0 - standard.sale_tax_rate), 9.0 + standard.freight + standard.service))
    assert(is_equal_approx(standard.service, 0.5 * 4 * 4 / 22.5 + 0.02 * 9))
    var loader := CsvLoader.new()
    for row in loader.load_csv_dicts("res://data/key_items.csv"):
        world.key_items[row.key_id] = row
    world.player["key_items"] = {"toll_pass_pilton": 1, "guild_permit_father": 1}
    assert(is_equal_approx(world._travel_tax_multiplier_for_city("RE0003"), 0.81))
    var empty := model.tax_privileges(world.key_items, {})
    var actor := model.tax_privileges(world.key_items, world.player.key_items)
    assert(empty.is_empty() and is_equal_approx(actor.RE0003, 0.9) and not actor.has("RE0024"))
    var comparison := model.actual_paths(20.0, 40.0, actor)
    var ordinary := model.actual_paths(20.0, 40.0)
    assert(comparison.RE0003.RE0005.tax < ordinary.RE0003.RE0005.tax)
    assert(model.procure("RE0003", "RE0005", 9.0, 4.0) == standard)
    assert(is_equal_approx(model.edge_cost("RT04", "RE0001", 22.5).tax, 0.05 * 22.5 * 1.15))
    assert(model.procure("RE0003", "RE0003", 9.0, 4.0).price == 9.0)
    assert(model.procure("RE0003", "RE0005", INF, 4.0).is_empty())
    assert(model.procure("RE0003", "RE0005", 0.0, 4.0).is_empty())
    assert(model.procure("RE0003", "RE0005", 9.0, 24.0).is_empty())
    assert(model.procure("RE0003", "RE0005", 9.0, 31.0).is_empty())
    assert(model.actual_paths(-1.0, 40.0).is_empty())
    assert(model.actual_paths(41.0, 40.0).is_empty())
    assert(model.actual_paths(1.0, 40.0, {"RE0003": 0.0}).is_empty())
    world.free()
    loader.free()


func _paths() -> void:
    var model := Routes.new()
    var cities := {"a": {"rank": 5, "province": "p"}, "b": {"rank": 5, "province": "p"},
        "c": {"rank": 5, "province": "p"}, "d": {"rank": 5, "province": "p"}}
    var roads := [
        {"route_id": "z", "from": "a", "to": "d", "days": 1, "toll": 10.0},
        {"route_id": "b", "from": "a", "to": "b", "days": 1, "toll": 0.0},
        {"route_id": "bd", "from": "b", "to": "d", "days": 1, "toll": 0.0},
        {"route_id": "c", "from": "a", "to": "c", "days": 1, "toll": 0.0},
        {"route_id": "cd", "from": "c", "to": "d", "days": 1, "toll": 0.0}]
    assert(model.configure(cities, roads, Routes.DEFAULT_COSTS))
    var fingerprint := model.fingerprint()
    assert(model.standard_path("a", "d").routes == ["b", "bd"])
    roads.reverse()
    assert(model.configure(cities, roads, Routes.DEFAULT_COSTS) and model.fingerprint() == fingerprint)
    assert(model.configure(cities, roads, Routes.DEFAULT_COSTS, ["bd"]))
    assert(model.fingerprint() != fingerprint and model.standard_path("a", "d").routes == ["c", "cd"])
    assert(model.configure(cities, roads, Routes.DEFAULT_COSTS, ["bd", "cd", "z"]))
    assert(model.standard_path("a", "d").is_empty())
    assert(model.configure(cities, roads, Routes.DEFAULT_COSTS) and model.fingerprint() == fingerprint)
    var bad := Routes.DEFAULT_COSTS.merged({"travel_per_day": INF}, true)
    assert(not model.configure(cities, roads, bad) and model.fingerprint() == fingerprint)
