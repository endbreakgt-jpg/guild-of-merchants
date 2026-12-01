extends SceneTree

const Trade = preload("res://scripts/external_trade_system.gd")

func _initialize() -> void:
    call_deferred("run")

func _route(id: String, city: String, imports: int, exports: int) -> Dictionary:
    return {"route_id":id,"city_id":city,"market_id":"market","transport_mode":"land",
        "period_days":1,"phase_day":0,"enabled":1,"capacity":imports+exports,
        "import_capacity":imports,"export_capacity":exports,"priority":0}

func _good(route: String, pid: String, direction: String, priority: int) -> Dictionary:
    return {"route_id":route,"product_id":pid,"direction":direction,"max_qty":2,
        "price_mult":1,"reserve_ratio":2,"priority":priority,"enabled":1}

func _limit(pid: String, direction: String, qty: int) -> Dictionary:
    return {"market_id":"market","product_id":pid,"direction":direction,"max_per_day":qty}

func _execute(system, day: int, stock: Dictionary, fail: bool = false) -> Array:
    var events: Array = []
    var execute := func(_city,_pid,_d,_q,_p,_m,_route): return not fail
    var collect := func(row): events.append(row)
    assert(system.start_day(day))
    assert(not system.start_day(day))
    system.run_phase(day,"import",stock,execute,collect)
    system.run_phase(day,"export",stock,execute,collect)
    var count := events.size()
    system.run_phase(day,"export",stock,execute,collect)
    assert(events.size() == count)
    return events

func _fixture() -> void:
    var system := Trade.new()
    var definitions := {"old":{"size":1,"base":10.0}}
    var cities := {"A":{},"B":{}}
    var stock := {"A":{"old":{"qty":10,"target":2}},"B":{}}
    var tables := {"markets":[{"market_id":"market","border_kind":"unknown","enabled":1}],
        "routes":[_route("A","A",3,2),_route("B","B",1,1)],
        "goods":[_good("A","old","import",2),_good("B","old","import",2),_good("A","old","export",2)],
        "limits":[_limit("old","import",2),_limit("old","export",4)]}
    system.configure(tables,cities,definitions,{},"balanced_v1")
    var base := _execute(system,1,stock)
    assert(base[0].executed == 2 and base[1].status == "market_limit" and base[2].executed == 2)
    # New master product with size 3 and decay metadata. No implicit trade.
    definitions["fixture"] = {"size":3,"base":5,"decay_rate":0.25}
    system.configure(tables,cities,definitions,{},"balanced_v1")
    assert(_execute(system,1,stock) == base)
    tables.goods.append(_good("A","fixture","import",1))
    system.configure(tables,cities,definitions,{},"balanced_v1")
    assert(not system.errors.is_empty() and _execute(system,1,stock) == base)
    tables.limits.append(_limit("fixture","import",1))
    system.configure(tables,cities,definitions,{},"balanced_v1")
    var trade := _execute(system,1,stock)
    assert(trade[0].executed == 1 and trade[0].capacity_used == 3)
    assert(trade[1].pid == "old" and trade[1].status == "route_capacity")
    assert(trade[2].executed == 1 and trade[3].executed == 2)
    assert(system.set_multiplier("A",0.5))
    stock.A.old.qty = 4
    trade = _execute(system,2,stock)
    assert(trade[0].status == "route_capacity" and trade[3].status == "protected_stock")
    # Failed settlement leaves both directional and market budgets untouched.
    trade = _execute(system,3,stock,true)
    for item in trade:
        assert(item.capacity_used == 0 and item.market_before == item.shared_limit_left)
    assert(system.last_trade_day == 2)
    tables.routes[0].export_capacity = 3
    system.configure(tables,cities,definitions,{},"balanced_v1")
    assert(not system.routes.has("A") and not system.errors.is_empty())

func _world(profile: String, with_ui: bool = false, finance: String = "legacy"):
    var world = load("res://scenes/world.tscn").instantiate()
    if not with_ui:
        for child in world.get_children():
            child.free()
    world.external_trade_profile = profile
    world.external_trade_mode = "external"
    world.finance_mode = finance
    root.add_child(world)
    return world

func _save_fixture() -> void:
    var w = _world("balanced_v1")
    w.day = 130
    w._external_trade.restore_runtime({"EX_PILTON":0.0},129)
    assert(w.save_to_slot(1), w.save_message)
    var payload: Dictionary = w._make_save_payload()
    payload.meta.erase("external_trade_profile")
    assert(w._save.prepare(payload,w._save_defaults,w._master,w.turns_per_day).is_empty())
    payload.meta.master_revision = 3
    var prepared: Dictionary = w._save.prepare(payload,w._save_defaults,w._master,w.turns_per_day)
    assert(prepared.external_trade_profile == "test_v1" and prepared.trade.last_trade_day == 129)
    payload.meta.external_trade_profile = "unknown"
    assert(w._save.prepare(payload,w._save_defaults,w._master,w.turns_per_day).is_empty())
    w.free()
    w = _world("test_v1")
    var before: Dictionary = w._extract_save_state().duplicate(true)
    assert(not w.load_from_slot(3) and w._extract_save_state() == before)
    assert(w.load_from_slot(1), w.save_message)
    assert(w.external_trade_profile == "balanced_v1")
    assert(w._external_trade.last_trade_day == 129 and float(w._external_trade.multipliers.EX_PILTON) == 0.0)
    assert(not w._external_trade.start_day(129))
    w.free()

func _version_fixture() -> void:
    var w = _world("test_v1", true)
    var version: String = w.game_version()
    assert(version == "0.4.0-dev.7" and ProjectSettings.get_setting("application/config/version") == version)
    assert(w.get_node("GameHUD/GameVersion").text == version)
    var files: Array[String] = [w.export_action_log_txt(),w.export_economy_report_txt(),w.export_economy_snapshot_csv()]
    for path in files:
        assert(FileAccess.get_file_as_string(path).contains(version))
    w.free()

func _failure_fixture() -> void:
    var w = _world("balanced_v1", false, "accounting")
    var city := "RE0003"
    var product := "PR003"
    var balance: float = w.city_private[city]
    var before: Dictionary = w.stock[city].duplicate(true)
    w.city_private.erase(city)
    assert(not w._external_transfer(city,product,"import",1,5.0,"XM_SEA","EX_PILTON"))
    assert(w.stock[city] == before)
    w.city_private[city] = balance
    var blocked := FileAccess.open("user://exports",FileAccess.WRITE)
    assert(blocked != null)
    blocked.close()
    assert(not w.start_economy_trace() and not w.get_economy_trace_status().error.is_empty())
    var day_before: int = w.day
    w.step_one_day()
    assert(w.day == day_before + 1)
    assert(DirAccess.remove_absolute("user://exports") == OK)
    w.free()

func run() -> void:
    if not OS.has_environment("XDG_DATA_HOME") or DirAccess.dir_exists_absolute("user://saves"):
        quit(1)
        return
    _fixture()
    _save_fixture()
    _failure_fixture()
    _version_fixture()
    print("EXTERNAL_BALANCE_CASES_OK")
    quit()
