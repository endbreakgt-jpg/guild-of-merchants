extends SceneTree

const Demand = preload("res://scripts/demand_system.gd")
const Pilton := "RE0003"
const Wool := "PR002"
const OtherInput := "PR003"
const Cloth := "PR020"

func _initialize() -> void:
    call_deferred("run")

func _world(mode: String = "finite"):
    var world = load("res://scenes/world.tscn").instantiate()
    for child in world.get_children():
        child.free()
    world.finance_mode = mode
    world.external_trade_mode = "external"
    world.external_trade_profile = "balanced_v1"
    world.logistics_demand_mode = "demand_v1"
    root.add_child(world)
    return world

func _targets() -> void:
    var model := Demand.new()
    var targets := model.logistics_targets(0.8, 2.0, 0, 5.0, 12.5, 0.8, 1.0)
    assert(targets.net_requirement == 14 and targets.replenishment_target == 14)
    assert(targets.source_protection_target == 14)
    assert(targets.replenishment_target - 4 - 2 == 8)
    targets = model.logistics_targets(0.8, 2.0, 2.9, 5.0, 12.5, 0.8, 1.0)
    assert(targets.net_requirement == 0 and targets.replenishment_target == 10)
    assert(targets.source_protection_target == 12.5)
    assert(not Demand.valid_logistics_days(-1) and not Demand.valid_logistics_days(INF))
    assert(not Demand.valid_logistics_days("5") and not Demand.valid_logistics_days(NAN))
    assert(Demand.valid_logistics_days(0.5))
    print("A-03 OK")

func _demand(w) -> void:
    var unregistered := "PR017"
    w.stock[Pilton].erase(unregistered)
    w._master.stock[Pilton].erase(unregistered)
    w._demand.city_overrides[Pilton] = {Wool:0.0}
    assert(w.get_logistics_demand(Pilton, unregistered).household_today == 0.0)
    w._demand.city_overrides[Pilton][unregistered] = 1.5
    var unregistered_demand: Dictionary = w.get_logistics_demand(Pilton, unregistered)
    assert(unregistered_demand.household_daily_average > 0.0 and not unregistered_demand.registered)
    assert(not w.stock[Pilton].has(unregistered))
    w.industries_by_city = {Pilton:[
        {"industry_id":"first", "out_pid":Cloth, "out_per_day":2.0, "level":2,
            "inputs":{Wool:2.0, OtherInput:1.0}},
        {"industry_id":"second", "out_pid":Cloth, "out_per_day":1.0, "inputs":{Wool:1.0}},
        {"industry_id":"inactive", "out_pid":Cloth, "out_per_day":100.0, "enabled":0,
            "inputs":{Wool:2.0}, "last_out":99.0},
    ]}
    w.stock[Pilton].erase(Wool)
    w.stock[Pilton].erase(Cloth)
    w._ensure_stock_record(Pilton, OtherInput)
    w.stock[Pilton][OtherInput].qty = 0.0
    var markets: Dictionary = w.stock.duplicate(true)
    var workshop_states: Dictionary = w.industries_by_city.duplicate(true)
    var funds: Dictionary = w.city_private.duplicate()
    seed(83)
    var next_random := randi()
    seed(83)
    var wool: Dictionary = w.get_logistics_demand(Pilton, Wool)
    assert(randi() == next_random)
    assert(wool.industry_max_input == 6.0 and wool.industry_actual_input == 0.0)
    assert(wool.household_daily_average == 0.0 and wool.market_target == 0.0)
    assert(wool.net_requirement == 30.0 and not wool.registered)
    assert(w.get_logistics_demand(Pilton, Cloth).workshop_max_output == 3.5)
    assert(w.get_logistics_demand(Pilton, Cloth).workshop_supply_forecast == 0.0)
    assert(w.stock == markets and w.city_private == funds and w.industries_by_city == workshop_states)
    w._tick_industries()
    assert(w.get_logistics_demand(Pilton, Wool).industry_unmet == 6.0)
    w.stock[Pilton][Wool].qty = 5.0
    w.stock[Pilton][OtherInput].qty = 1.0
    w._tick_industries()
    wool = w.get_logistics_demand(Pilton, Wool)
    assert(wool.industry_max_input == 6.0 and wool.industry_actual_input == 3.0 and wool.industry_unmet == 3.0)
    var cloth: Dictionary = w.get_logistics_demand(Pilton, Cloth)
    assert(cloth.workshop_actual_output == 2.0 and cloth.workshop_supply_forecast == 2.0)
    w.enable_industries = false
    assert(w.get_logistics_demand(Pilton, Wool).industry_max_input == 0.0)
    assert(w.get_logistics_demand(Pilton, Cloth).workshop_supply_forecast == 0.0)
    w.stock[Pilton][OtherInput].prod = 4.0
    w.day = 0
    var winter: Dictionary = w.get_logistics_demand(Pilton, OtherInput)
    assert(is_equal_approx(winter.base_production_today, 0.2))
    assert(is_equal_approx(winter.base_supply_forecast, 0.2))
    w.day = 120
    var spring: Dictionary = w.get_logistics_demand(Pilton, OtherInput)
    assert(spring.base_production_today == 4.0 and spring.base_supply_forecast <= 4.0)
    w.stock[Pilton][Wool].prod = 20.0
    assert(w.get_logistics_demand(Pilton, Wool).net_requirement == 0.0)
    print("A-02 OK")

func _configure_commission(w, t: Dictionary) -> String:
    t.province_lock = false
    var dst: String = w.adj[t.city][0]
    w._ensure_stock_record(t.city, Wool)
    w._ensure_stock_record(dst, Wool)
    w.stock[t.city][Wool].qty = 100.0
    w.stock[dst][Wool].qty = 0.0
    w.stock[dst][Wool].target = 10.0
    return dst

func _cargo(w) -> void:
    w.enable_industries = false
    var carrier: Dictionary = w.traders[0]
    var src: String = carrier.city
    var dst := _configure_commission(w, carrier)
    var receiver: Dictionary
    var seller: Dictionary
    for actor in w.traders:
        if actor.role == "profit" and seller.is_empty():
            seller = actor
        if actor.role == "logistics" and actor.id != carrier.id and receiver.is_empty():
            receiver = actor
    receiver.enroute = true
    receiver.dest = dst
    receiver.cargo[Wool] = 2
    receiver.carrier_job = {"movement_kind":"commission", "destination_city":dst, "product_id":Wool, "quantity":2}
    seller.enroute = true
    seller.dest = dst
    seller.cargo[Wool] = 3
    var demand: Dictionary = w.get_logistics_demand(dst, Wool)
    assert(demand.incoming_confirmed == 2 and demand.incoming_provisional == 3)
    assert(demand.incoming_total == 5 and is_equal_approx(demand.additional_need, demand.replenishment_target - 5))
    assert(w._incoming_cargo()[dst][Wool] == 5)
    var commit_qty: int = w._commission_offer(carrier, src, dst, Wool, w._commission_incoming(), 100, 0, "test").quantity
    assert(commit_qty == floori(demand.additional_need))
    var one_unit_size: int = w.products[Wool].size
    assert(w._commission_offer(carrier, src, dst, Wool, w._commission_incoming(), one_unit_size - 1, 0, "test").is_empty())
    var direct_offer: Dictionary = w._commission_offer(carrier, src, dst, Wool, w._commission_incoming(), 100, 0, "test")
    var empty_offer: Dictionary = w._commission_offer(carrier, src, dst, Wool, w._commission_incoming(), 100, 3, "test")
    assert(is_equal_approx(direct_offer.score * direct_offer.days, empty_offer.score * (empty_offer.days + 3)))
    carrier.province_lock = true
    carrier.home_province = "blocked"
    assert(not w._dispatch_commission(carrier, direct_offer))
    carrier.province_lock = false
    w.stock[dst].erase(Wool)
    assert(w._commission_offer(carrier, src, dst, Wool, w._commission_incoming(), 100, 0, "test").is_empty())
    w._ensure_stock_record(dst, Wool)
    w.stock[dst][Wool].target = 10.0
    w.stock[src][Wool].qty = 0.0
    receiver.dest = src
    receiver.carrier_job.destination_city = src
    var origin: Dictionary = w.get_logistics_demand(src, Wool)
    assert(origin.incoming_confirmed == 2 and origin.exportable_surplus == 0.0)
    assert(not w._dispatch_commission(carrier, direct_offer))
    w.stock[src][Wool].qty = 100.0
    seller.cargo[Wool] = 200
    assert(not w._dispatch_commission(carrier, direct_offer))
    w.enable_commission_logistics = false
    w.logistics_demand_mode = "legacy"
    var own_trade: Dictionary = w._best_trade_from(src, carrier)
    w.logistics_demand_mode = "demand_v1"
    assert(w._best_trade_from(src, carrier) == own_trade)
    print("A-04 OK")

func _save_and_settlement(w, count_as_legacy: bool) -> void:
    var carrier: Dictionary = w.traders[0]
    var src: String = carrier.city
    var dst := _configure_commission(w, carrier)
    w.logistics_demand_days = 5.5
    var offer: Dictionary = w._commission_offer(carrier, src, dst, Wool, {}, 100, 0, "test")
    assert(offer.quantity > 2)
    var starting_stock: float = w.stock[src][Wool].qty
    if not count_as_legacy:
        var unit_cost: float = offer.quoted_goods_price + offer.unit_reward
        w.city_private[dst] = 1.0
        assert(not w._dispatch_commission(carrier, offer))
        assert(w.city_private[dst] == 1.0 and w.stock[src][Wool].qty == starting_stock)
        w.city_private[dst] = w.logistics_reward_base + 2.0 * unit_cost
    assert(w._dispatch_commission(carrier, offer))
    var moved: int = carrier.carrier_job.quantity
    assert(w.stock[src][Wool].qty == starting_stock - moved)
    if not count_as_legacy:
        assert(moved == 2 and is_zero_approx(w.city_private[dst]))
    var slot := 1
    if count_as_legacy:
        slot = 2
    assert(w.save_to_slot(slot), w.save_message)
    w.logistics_demand_mode = "legacy"
    w.logistics_demand_days = 10.0
    assert(w.load_from_slot(slot), w.save_message)
    assert(w.logistics_demand_mode == "demand_v1" and w.logistics_demand_days == 5.5)
    carrier = w.traders[0]
    var job: Dictionary = carrier.carrier_job.duplicate()
    var before: float = w.stock[dst][Wool].qty
    var cash: float = carrier.cash
    if not count_as_legacy:
        var funds: float = w.city_private[src]
        assert(w._finish_carrier_leg(carrier) and not w._finish_carrier_leg(carrier))
        assert(is_equal_approx(w.city_private[src] - funds, job.goods_amount))
    else:
        assert(not job.has("settlement_model"))
        assert(w._finish_carrier_leg(carrier) and not w._finish_carrier_leg(carrier))
    assert(is_equal_approx(w.stock[dst][Wool].qty - before, moved))
    assert(is_equal_approx(carrier.cash - cash, job.reward))
    assert(carrier.cargo[Wool] == 0)

func _save_validation(w) -> void:
    assert(w.save_to_slot(3), w.save_message)
    var path: String = w._slot_path(3)
    var old_payload: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
    old_payload.meta.erase("logistics_demand_mode")
    old_payload.meta.erase("logistics_demand_days")
    _write_fixture(path, old_payload)
    assert(w.load_from_slot(3), w.save_message)
    assert(w.logistics_demand_mode == "legacy" and w.logistics_demand_days == 5.0)
    var state: Dictionary = w._extract_save_state().duplicate(true)
    var funds: Dictionary = w.city_private.duplicate()
    old_payload.meta.logistics_demand_mode = "unsupported"
    _write_fixture(path, old_payload)
    assert(not w.load_from_slot(3) and w._extract_save_state() == state and w.city_private == funds)
    old_payload.meta.logistics_demand_mode = "demand_v1"
    old_payload.meta.logistics_demand_days = 0
    _write_fixture(path, old_payload)
    assert(not w.load_from_slot(3) and w._extract_save_state() == state and w.city_private == funds)
    w.logistics_demand_mode = "bad"
    w.logistics_demand_days = INF
    assert(w.logistics_demand_mode == "legacy" and w.logistics_demand_days == 5.0)
    var old_slot := 4
    var old_world := {"meta":{"ver":2,"day":w.day,"demand_model":w.demand_save_model()},
        "state":{"day":w.day,"player":w.player,"stock":w.stock}}
    _write_fixture(w._slot_path(old_slot), old_world)
    w.logistics_demand_mode = "demand_v1"
    w.logistics_demand_days = 9.0
    assert(w.load_from_slot(old_slot), w.save_message)
    assert(w.logistics_demand_mode == "legacy" and w.logistics_demand_days == 5.0)
    print("A-06 OK (ver.2 and ver.3)")

func _write_fixture(path: String, data: Dictionary) -> void:
    var file := FileAccess.open(path, FileAccess.WRITE)
    assert(file != null)
    file.store_string(JSON.stringify(data, "", false, true))
    file.close()

func _trace_failure() -> void:
    var off = _world()
    var failed = _world()
    assert(off.day == failed.day)
    for world in [off, failed]:
        seed(40401)
        world.init_traders()
        world._weather_init_forecast()
    var file := FileAccess.open("user://exports", FileAccess.WRITE)
    assert(file != null)
    file.close()
    assert(not failed.start_economy_trace())
    var starting_day: int = failed.day
    seed(40402)
    off.step_one_day()
    var next_random := randi()
    seed(40402)
    failed.step_one_day()
    assert(failed.day == starting_day + 1 and not failed._trace.active)
    assert(randi() == next_random and off._extract_save_state() == failed._extract_save_state())
    assert(off.city_private == failed.city_private)
    off.free()
    failed.free()
    print("B-02 trace failure fixture OK")

func run() -> void:
    if not OS.has_environment("XDG_DATA_HOME") or DirAccess.dir_exists_absolute("user://saves") \
            or DirAccess.dir_exists_absolute("user://exports") or FileAccess.file_exists("user://exports"):
        push_error("Use a fresh, isolated XDG_DATA_HOME for generated save fixtures.")
        quit(1)
        return
    assert(ProjectSettings.get_setting("application/config/version") in ["0.4.0-dev.9", "0.4.0-dev.10", "0.4.0-dev.11", "0.4.0-dev.12", "0.4.0-dev.13", "0.4.0-dev.14"])
    _targets()
    var world = _world()
    _demand(world)
    world.free()
    world = _world()
    _cargo(world)
    world.free()
    world = _world()
    _save_and_settlement(world, false)
    _save_validation(world)
    world.free()
    world = _world("legacy")
    _save_and_settlement(world, true)
    print("A-05 OK (finite quantity and old public escrow)")
    world.free()
    _trace_failure()
    print("T1 completed")
    quit()
