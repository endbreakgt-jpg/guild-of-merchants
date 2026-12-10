extends SceneTree

const PurposeStock = preload("res://scripts/purpose_stock.gd")
const PROFILE := {"start_day": 119, "price_policy": "local_v1",
    "market_reconstruction_mode": PurposeStock.MODE}


func _initialize() -> void:
    call_deferred("_run")


func world(mode: bool = true) -> World:
    var w := World.new()
    w.finance_mode = "finite"
    w.external_trade_mode = "off"
    var options := PROFILE.duplicate()
    if not mode:
        options.erase("market_reconstruction_mode")
    var result := w.select_economy_profile("economy_v1", options)
    assert(result.ok, str(result))
    root.add_child(w)
    assert(w.economy_profile_status().ok, str(w.economy_profile_status()))
    return w


func _run() -> void:
    var old := world(false)
    var isolated := world()
    var purpose: PurposeStock = isolated._market_trial._purpose
    assert(isolated.stock == old.stock and isolated.price == old.price)
    assert(isolated._market_trial_funds() == old._market_trial_funds())
    assert(purpose.priority.size() == 82 and not purpose.priority.has("PR081"))
    var multiple := 0
    for ranks in purpose.priority.values():
        multiple += int(ranks.length() > 1)
    assert(multiple == 24)
    var catalog := isolated._market_trial.get_catalog()
    var source := FileAccess.get_file_as_string(PurposeStock.PRIORITY_PATH).strip_edges()
    for damaged in [source + "\nPR003,IH", source.replace("PR003,IH", "PR003,HH"),
            source.replace("PR003,IH\n", ""), source + "\nPR081,H", source + "\nPR999,P"]:
        assert(PurposeStock.read_priority(damaged, catalog.products).is_empty())
    var totals := {}
    for city in isolated.stock:
        totals[city] = {}
        for pid in isolated.stock[city]:
            totals[city][pid] = isolated.stock[city][pid].qty
            var v := purpose.view(city, pid)
            assert(v.registered and v.free == totals[city][pid] and v.assigned.is_empty())
    assert(purpose.valid(totals) and not purpose.view("RE0001", "PR081").circulating)
    assert(isolated.traders.is_empty() and isolated.water_routes.is_empty() and isolated._player_contracts == null)
    assert(not isolated.enable_water_logistics and not isolated.enable_travel_events and not isolated.enable_player_decay)
    assert(not isolated.select_economy_profile("economy_v1", PROFILE).ok)
    assert(not isolated.player_buy("PR003", 1) and not isolated.player_sell("PR003", 1))
    assert(not isolated.player_move("RE0002") and not isolated.consign("RE0001", "PR003", 1))
    assert(not isolated.contracts_can_accept() and not isolated.debug_test_inventory_begin())
    assert(isolated.warehouse_deposit(["player", "YOU", ""], "RE0001", "PR003", 1, 1) == -1)
    isolated.step_one_day()
    isolated.finalize_day()
    isolated._add_stock_inflow("RE0001", "PR003", 1)
    assert(isolated.day == 119 and isolated.stock == old.stock and purpose.valid(totals))

    var fixture := purpose.fork() as PurposeStock
    var row: Dictionary = fixture.rows.RE0001.PR003
    row.free -= 0.75
    row.assigned.household = 0.75
    assert(fixture.valid(totals) and fixture.view("RE0001", "PR003").assigned.household == 0.75)
    assert(purpose.rows.RE0001.PR003.assigned.is_empty())
    row.protected = row.free + 1.0
    assert(not fixture.valid(totals))
    row.protected = 0.0
    row.assigned.invalid = 0.0
    assert(not fixture.valid(totals))
    row.assigned.erase("invalid")
    row.free += 1.0
    assert(not fixture.valid(totals))
    print("MR-1 U1 category, isolation and allocation validation OK")
    old.free()
    isolated.free()
    quit()
