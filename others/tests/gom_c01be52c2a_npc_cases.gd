extends SceneTree

const Recirculation = preload("res://scripts/npc_recirculation.gd")
const Finance = preload("res://scripts/finance_system.gd")

func _initialize() -> void:
    call_deferred("run")

func _world(mode: String, finance_mode: String = "accounting"):
    var w = load("res://scenes/world.tscn").instantiate()
    for child in w.get_children():
        child.free()
    w.finance_mode = finance_mode
    w.private_funds_per_rank = 0.0
    w.npc_recirculation_mode = mode
    root.add_child(w)
    seed(40401)
    w.init_traders()
    w._weather_init_forecast()
    return w

func _test_services(w) -> void:
    var npc: Dictionary = w.traders[0]
    var poor: Dictionary = w.traders[1]
    var incoming: Dictionary = w.traders[2]
    var negative: Dictionary = w.traders[3]
    npc.cash = 2501.0
    poor.cash = 0.4
    negative.cash = -10.0
    incoming.enroute = true
    incoming.arrival_day = 126
    w.day = 126
    var stock: Dictionary = w.stock.duplicate(true)
    assert(w.start_economy_trace(false))
    w._pay_npc_daily_services()
    assert(npc.cash == 2480.0 and poor.cash == 0.0 and negative.cash == -10.0)
    assert(incoming.cash == 200.0)
    var positions: Dictionary = w.city_private.duplicate()
    w._pay_npc_daily_services()
    assert(w.city_private == positions and w.stock == stock)
    assert(w.stop_economy_trace())
    print("SERVICE_TRACE=", ProjectSettings.globalize_path(w._trace.path))
    incoming.enroute = false
    # The extra charge uses the balance after the 1G basic charge.
    npc.cash = 510.0
    w.day = 133
    w._pay_npc_daily_services()
    assert(is_equal_approx(npc.cash, 508.82))
    npc.cash = 501.0
    w.day = 140
    w._pay_npc_daily_services()
    assert(npc.cash == 500.0)

func _test_carrier(w) -> void:
    var npc: Dictionary = w.traders[0]
    npc.cash = 0.4
    var plan: Dictionary = w._best_commission(npc, npc.city, {}, 0)
    assert(not plan.is_empty())
    var src: String = npc.city
    var dst: String = plan.destination_city
    var stock_before: float = w.stock[src][plan.product_id].qty
    var payer_before: float = w.city_private[dst]
    var treasury_before: float = w.cities[dst].funds
    var private_before: Dictionary = w.city_private.duplicate()
    w.city_private.erase(dst)
    var before: Dictionary = npc.duplicate(true)
    assert(not w._dispatch_commission(npc, plan))
    assert(npc == before and w.stock[src][plan.product_id].qty == stock_before)
    assert(w.cities[dst].funds == treasury_before)
    w.city_private = private_before.duplicate()
    # The public toll/tax leg comes after the two escrow legs.
    w.cities[dst].funds = INF
    assert(not w._dispatch_commission(npc, plan))
    assert(npc == before and w.stock[src][plan.product_id].qty == stock_before)
    assert(w.city_private == private_before and w.cities[dst].funds == INF)
    w.cities[dst].funds = treasury_before
    assert(w._dispatch_commission(npc, plan))
    var job: Dictionary = npc.carrier_job.duplicate(true)
    var cost: Dictionary = job.recirculation_travel
    var edge: Dictionary = w._calc_edge_travel_cost(src, dst, job.capacity_used)
    assert(npc.cash == 0.0 and cost.quoted == edge.total and cost.paid == 0.4)
    assert(is_equal_approx(cost.private_paid, 0.4 * edge.travel / edge.total))
    assert(is_equal_approx(w.cities[dst].funds, treasury_before + cost.public_paid))
    assert(is_equal_approx(w.city_private[dst], payer_before - job.goods_amount - job.reward + cost.private_paid))
    assert(not w._dispatch_commission(npc, plan))

    var invalid: Dictionary = w._make_save_payload()
    invalid.meta.npc_recirculation.extra_period = 0
    assert(w._save.prepare(invalid, w._save_defaults, w._master, w.turns_per_day).is_empty())
    invalid.meta.npc_recirculation.extra_period = 7
    invalid.state.erase("npc_last_stay_day")
    assert(w._save.prepare(invalid, w._save_defaults, w._master, w.turns_per_day).is_empty())
    w._npc_last_stay_day = w.day
    assert(w.save_to_slot(1), w.save_message)
    assert(w.save_to_slot(1), w.save_message)
    var original: String = FileAccess.get_file_as_string(w._slot_path(1))
    var new_world = _world("off", "legacy")
    assert(new_world.start_economy_trace(false))
    assert(not new_world.load_from_slot(3) and new_world._trace.active)
    assert(new_world.load_from_slot(1, true), new_world.save_message)
    assert(not new_world._trace.active and new_world._trace.meta.end_reason == "load")
    assert(new_world.effective_npc_recirculation_mode() == "extended")
    assert(new_world._npc_last_stay_day == new_world.day)
    var carrier: Dictionary = new_world.traders[0]
    assert(carrier.carrier_job == job and carrier.cash == 0.0)
    assert(FileAccess.get_file_as_string(new_world._slot_path(1)) == original)
    var positions: Dictionary = new_world.city_private.duplicate()
    new_world._pay_npc_daily_services()
    assert(new_world.city_private == positions)
    new_world.day = carrier.arrival_day
    assert(new_world._finish_carrier_leg(carrier) and carrier.cash == job.reward)
    assert(not new_world._finish_carrier_leg(carrier))
    var empty := {"movement_kind":"empty", "source_city":dst, "destination_city":src,
        "days":new_world._route_days(dst, src)}
    var pre_empty: float = carrier.cash
    assert(new_world._depart_empty_carrier(carrier, empty))
    assert(is_equal_approx(carrier.cash, pre_empty - empty.recirculation_travel.paid))
    assert(not new_world._depart_empty_carrier(carrier, empty))
    new_world.free()

func _test_preexisting_job() -> void:
    var w = _world("off")
    var npc: Dictionary = w.traders[0]
    var plan: Dictionary = w._best_commission(npc, npc.city, {}, 0)
    assert(w._dispatch_commission(npc, plan))
    assert(not npc.carrier_job.has("recirculation_travel"))
    var saved: Dictionary = w._make_save_payload()
    saved.meta.erase("npc_recirculation")
    saved.state.erase("npc_last_stay_day")
    var candidate: Dictionary = w._save.prepare(saved, w._save_defaults, w._master, w.turns_per_day)
    assert(candidate.recirculation.mode == "off" and candidate.last_stay_day == -1)
    # Isolated trial switch to check that an existing job is never charged.
    var active: Dictionary = Recirculation.DEFAULTS.duplicate()
    active.mode = "extended"
    w._restore_npc_recirculation(active, -1)
    w.day = npc.arrival_day
    var cash: float = npc.cash
    var reward: float = npc.carrier_job.reward
    w._pay_npc_daily_services()
    assert(npc.cash == cash)
    assert(w._finish_carrier_leg(npc) and npc.cash == cash + reward)
    w.free()

func _test_trace_failure() -> void:
    var w = _world("extended")
    var target := ProjectSettings.globalize_path("user://exports")
    assert(DirAccess.rename_absolute(target, target + ".fixture_backup") == OK)
    var blocking := FileAccess.open(target, FileAccess.WRITE)
    assert(blocking != null)
    blocking.close()
    assert(not w.start_economy_trace(false))
    var before: int = w.day
    w.step_one_day()
    assert(w.day == before + 1 and w._npc_last_stay_day == w.day)
    assert(DirAccess.remove_absolute(target) == OK)
    assert(DirAccess.rename_absolute(target + ".fixture_backup", target) == OK)
    w.free()

func _test_zero_balances() -> void:
    var w = _world("extended")
    for npc in w.traders:
        npc.cash = 0.0
    for city in w.cities:
        w.cities[city].funds = 0.0
    assert(w.start_economy_trace(false))
    for i in range(12):
        w.step_one_day()
    assert(w.stop_economy_trace())
    var summary: Dictionary = w._trace.totals
    assert(summary["role/logistics"].get("recirculation_rewards", 0.0) > 0.0)
    assert(summary["role/logistics"].get("commission_shortages", 0.0) > 0.0)
    assert(summary["role/profit"].get("departures", 0.0) == 0.0)
    assert(summary["role/profit"].get("npc_stay_service_paid", 0.0) == 0.0)
    print("ZERO_TRACE=", ProjectSettings.globalize_path(w._trace.path))
    w.free()

func run() -> void:
    if not OS.has_environment("XDG_DATA_HOME") or DirAccess.dir_exists_absolute("user://saves"):
        push_error("Use an empty XDG_DATA_HOME.")
        quit(1)
        return
    var w = _world("extended", "legacy")
    assert(w.effective_npc_recirculation_mode() == "off")
    w._pay_npc_daily_services()
    assert(w.traders[0].cash == 200.0)
    w.free()
    w = _world("extended")
    _test_services(w)
    w.free()
    w = _world("extended")
    _test_carrier(w)
    w.free()
    _test_preexisting_job()
    _test_trace_failure()
    _test_zero_balances()
    print("NPC_RECIRCULATION_CASES_OK")
    quit()
