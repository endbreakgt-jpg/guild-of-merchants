extends SceneTree

const Spending = preload("res://scripts/public_spending_system.gd")

func _initialize() -> void:
    call_deferred("run")

func _world(mode: String, finance: String = "accounting"):
    var w = load("res://scenes/world.tscn").instantiate()
    for child in w.get_children():
        child.free()
    w.finance_mode = finance
    w.public_spending_mode = mode
    w.enable_ports = false
    root.add_child(w)
    seed(40401)
    w.init_traders()
    w._weather_init_forecast()
    return w

func _check_modes_and_port(w) -> void:
    assert(w._public_ports["RE0003"].port_level > 0)
    var city := "fixture"
    w.cities[city] = {"rank":3,"funds":3.25,"treasury":99.0}
    w.city_private[city] = -9.0
    w.adj[city] = ["RE0001", "RE0001", "RE0002", city, "missing"]
    w._public_ports[city] = {"port_level":2}
    assert(Spending.road_degree(w, city) == 2)
    var settings: Dictionary = Spending.DEFAULTS.duplicate()
    settings.mode = "extended"
    w._restore_public_spending(settings, -1)
    w.day = 125
    w._pay_public_spending()
    assert(w.cities[city].funds == 3.25)
    w.day = 126
    var stock: Dictionary = w.stock.duplicate(true)
    var prices: Dictionary = w.price.duplicate(true)
    var routes: Array = w.routes.duplicate(true)
    var industry: Dictionary = w.industries_by_city.duplicate(true)
    seed(40401)
    var rng := randi()
    seed(40401)
    w._pay_public_spending()
    assert(randi() == rng)
    assert(w.cities[city].funds == 0.0 and w.city_private[city] == -5.75)
    assert(w.cities[city].treasury == 99.0)
    assert(w.stock == stock and w.price == prices and w.routes == routes and w.industries_by_city == industry)
    w.cities[city].funds = 1000.0
    w._pay_public_spending()
    assert(w.cities[city].funds == 1000.0)
    w.day = 133
    w._pay_public_spending()
    assert(w.cities[city].funds == 975.5 and w.city_private[city] == 18.75)
    w.cities[city].funds = -2.0
    w.day = 140
    w._pay_public_spending()
    assert(w.cities[city].funds == -2.0 and w.city_private[city] == 18.75)

    w.cities[city].funds = 154.5
    w.day = 147
    w._pay_public_spending()
    assert(w.cities[city].funds == 150.0)
    for mode in ["basic", "maintenance"]:
        settings.mode = mode
        w._restore_public_spending(settings, -1)
        w.cities[city].funds = 1000.0
        w._pay_public_spending()
        assert(w.cities[city].funds == (997.0 if mode == "basic" else 995.5))
    settings.mode = "extended"
    w._restore_public_spending(settings, -1)
    w.cities[city].funds = 1000.0
    w.city_private.erase(city)
    w._pay_public_spending()
    assert(w.cities[city].funds == 1000.0)
    w.city_private[city] = INF
    w.day = 154
    w._pay_public_spending()
    assert(w.cities[city].funds == 1000.0 and w.city_private[city] == INF)
    w.cities[city].erase("funds")
    w.city_private[city] = 0.0
    w.day = 161
    w._pay_public_spending()
    assert(not w.cities[city].has("funds") and w.city_private[city] == 0.0)
    # Paying two finite quotes would overflow the receiving private position.
    settings.admin_per_rank = 4.0e307
    settings.road_per_neighbor = 4.0e307
    w._restore_public_spending(settings, -1)
    w.cities[city].funds = 1.6e308
    w.city_private[city] = 1.65e308
    w._pay_public_spending()
    assert(w.cities[city].funds == 1.6e308 and w.city_private[city] == 1.65e308)

func _check_save(w) -> void:
    assert(not FileAccess.file_exists(w._slot_path(1)))
    w.day = 125
    assert(w.save_to_slot(1), w.save_message)
    w.day = 126
    w._pay_public_spending()
    assert(w.save_to_slot(1), w.save_message)
    var old_payload: Dictionary = w._make_save_payload()
    old_payload.meta.erase("public_spending")
    old_payload.state.erase("public_last_spending_day")
    var candidate: Dictionary = w._save.prepare(old_payload, w._save_defaults, w._master, w.turns_per_day)
    assert(candidate.public_spending.mode == "off" and candidate.last_spending_day == -1)
    var invalid: Dictionary = w._make_save_payload()
    invalid.meta.public_spending.extra_rate = 1.1
    assert(w._save.prepare(invalid, w._save_defaults, w._master, w.turns_per_day).is_empty())
    invalid.meta.public_spending.extra_rate = 0.05
    invalid.state.public_last_spending_day = w.day + 1
    assert(w._save.prepare(invalid, w._save_defaults, w._master, w.turns_per_day).is_empty())
    invalid.state.erase("public_last_spending_day")
    assert(w._save.prepare(invalid, w._save_defaults, w._master, w.turns_per_day).is_empty())
    var saved: Dictionary = w.city_private.duplicate()
    var original: String = FileAccess.get_file_as_string(w._slot_path(1))
    var restored = _world("off", "legacy")
    assert(restored.start_economy_trace(false))
    assert(not restored.load_from_slot(3) and restored._trace.active)
    assert(restored.load_from_slot(1), restored.save_message)
    assert(restored._trace.meta.end_reason == "load")
    assert(restored._public_last_spending_day == 126)
    for key in w._public_spending:
        assert(restored._public_spending[key] == w._public_spending[key])
    restored._pay_public_spending()
    assert(restored.city_private == saved)
    assert(restored.load_from_slot(1, true), restored.save_message)
    assert(restored.day == 125 and restored._public_last_spending_day == -1)
    restored.day = 126
    restored._pay_public_spending()
    assert(restored.city_private == saved)
    assert(FileAccess.get_file_as_string(restored._slot_path(1)) == original)
    restored.free()

func _check_zero_city(w) -> void:
    var city: String = w.player.city
    w.cities[city].funds = 0.0
    w.cities[city].treasury = 500.0
    w.day = 126
    var existing: Dictionary = w.city_private.duplicate()
    w._pay_public_spending()
    assert(w.city_private[city] == existing[city] and w.cities[city].treasury == 500.0)
    var pid := "PR002"
    assert(w.player_buy(pid, 1))
    assert(w.player_sell(pid, 1))
    var tax_funds: float = w.cities[city].funds
    assert(tax_funds > 0.0)
    w.day = 133
    w._pay_public_spending()
    assert(w.cities[city].funds == 0.0 and w.cities[city].treasury == 500.0)
    var dest: String = w.adj[city][0]
    assert(w.player_move(dest))
    for i in range(7):
        w.step_one_day()
    assert(w.player.city == dest)

func _check_zero_production(w) -> void:
    var city: String = w.player.city
    w.cities[city].funds = 0.0
    w.traders.clear()
    assert(w.start_economy_trace(false))
    w.step_one_day()
    assert(w.cities[city].funds == 0.0)
    var path: String = w._trace.path + "/city_product_flows_daily.csv"
    var csv := FileAccess.open(path, FileAccess.READ)
    var header := csv.get_csv_line()
    var produced := 0.0
    while csv.get_position() < csv.get_length():
        var row := csv.get_csv_line()
        if row[header.find("city_id")] == city:
            produced += float(row[header.find("base_produced")])
    assert(produced > 0.0)
    assert(w.stop_economy_trace())

func _check_trace_failure_and_escrow(w) -> void:
    var path := ProjectSettings.globalize_path("user://exports")
    var backup := path + ".fixture"
    assert(DirAccess.rename_absolute(path, backup) == OK)
    var marker := FileAccess.open(path, FileAccess.WRITE)
    assert(marker != null)
    marker.close()
    assert(not w.start_economy_trace(false))
    w.step_one_day()
    var amounts := {}
    for npc in w.traders:
        if npc.has("carrier_job"):
            amounts[npc.id] = npc.carrier_job.duplicate(true)
    assert(not amounts.is_empty())
    w.day = 126
    w._pay_public_spending()
    assert(w._public_last_spending_day == 126)
    for npc in w.traders:
        if amounts.has(npc.id):
            assert(npc.carrier_job == amounts[npc.id])
    assert(DirAccess.remove_absolute(path) == OK and DirAccess.rename_absolute(backup,path) == OK)

func run() -> void:
    if not OS.has_environment("XDG_DATA_HOME") or DirAccess.dir_exists_absolute("user://saves"):
        push_error("Use a fresh isolated XDG_DATA_HOME.")
        quit(1)
        return
    var w = _world("extended", "legacy")
    assert(w.effective_public_spending_mode() == "off")
    w.free()
    w = _world("extended")
    _check_modes_and_port(w)
    w.free()
    w = _world("extended")
    _check_save(w)
    w.free()
    w = _world("extended")
    _check_zero_city(w)
    w.free()
    w = _world("extended")
    _check_zero_production(w)
    w.free()
    w = _world("extended")
    _check_trace_failure_and_escrow(w)
    w.free()
    print("PUBLIC_SPENDING_CASES_OK")
    quit()
