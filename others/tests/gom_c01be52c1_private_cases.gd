extends SceneTree

const Finance = preload("res://scripts/finance_system.gd")

func _initialize() -> void:
    call_deferred("run")

func _new_world(mode: String, coefficient: float = 0.0):
    var w = load("res://scenes/world.tscn").instantiate()
    for child in w.get_children():
        child.free()
    w.finance_mode = mode
    w.private_funds_per_rank = coefficient
    root.add_child(w)
    seed(40401)
    w.init_traders()
    w._weather_init_forecast()
    return w

func _first_job(w) -> Dictionary:
    for npc in w.traders:
        if npc.get("carrier_job", {}).get("movement_kind") == "commission":
            return npc
    return {}

func _test_player(w) -> void:
    var city: String = w.player.city
    var pid := "PR002"
    var private_start: float = w.city_private[city]
    var cash_start: float = w.player.cash
    var price: float = w.get_ask_price(city, pid)
    assert(w.player_buy(pid, 4))
    assert(is_equal_approx(w.city_private[city], private_start + 4.0 * price))
    assert(is_equal_approx(w.player.cash, cash_start - 4.0 * price))
    var gross: float = w.get_bid_price(city, pid)
    var tax: float = gross * w.get_trade_tax_rate(city)
    var funds: float = w.cities[city].funds
    var balance: float = w.city_private[city]
    assert(w.player_sell(pid, 1))
    assert(is_equal_approx(w.city_private[city], balance - gross))
    assert(is_equal_approx(w.cities[city].funds, funds + tax))

    balance = w.city_private[city]
    assert(w.pay_maintenance(1) and w.pay_rumor(2))
    assert(w.apply_escort_offer_selection([{"base_fee":9.0}]))
    w.enable_fairs = true
    w.fair_schedule[city] = [{"start":w.day,"fee":5.0,"duration":3,"boost":2.0}]
    assert(w.join_fair(city))
    assert(is_equal_approx(w.city_private[city], balance + 17.0))
    assert(is_equal_approx(w.cities[city].funds, funds + tax))

    w.enable_stalls = true
    w.stall_base_rate = 12.0
    w.stall_fee_per_day = 100.0
    assert(w.consign(city, pid, 1, 0.5))
    balance = w.player.cash
    w._process_auto_sales()
    assert(w.player.cash < balance and w.cities[city].treasury > 0)
    assert(not w.stalls.has(city))
    w.enable_stalls = false

    var contract := {"id":"private_fixture", "state":"active", "kind":"deliver",
        "to":city, "pid":pid, "qty":20, "deadline_day":w.day + 1, "reward_cash":42.0}
    w._contracts_active.append(contract)
    balance = w.player.cash
    var private_before: Dictionary = w.city_private.duplicate()
    w.contracts_try_auto_deliver_at(city)
    assert(w.player.cash == balance)
    contract.qty = 1
    w.contracts_try_auto_deliver_at(city)
    w.contracts_try_auto_deliver_at(city)
    assert(is_equal_approx(w.player.cash, balance + 42.0))
    assert(w.city_private == private_before)
    w._contracts_active.pop_back()

    var dest: String = w.adj[city][0]
    var edge: Dictionary = w._calc_edge_travel_cost(city, dest, w._cargo_used(w.player))
    funds = w.cities[dest].funds
    balance = w.city_private[dest]
    var start: float = w.city_private[city]
    var escort: float = w.get_escort_cost(1, edge.days)
    assert(w.player_move(dest, 1))
    assert(is_equal_approx(w.cities[dest].funds, funds + edge.tax + edge.toll))
    assert(is_equal_approx(w.city_private[dest], balance + edge.travel))
    assert(is_equal_approx(w.city_private[city], start + escort))

func _test_batch(w) -> void:
    var city: String = w.player.city
    var payer := Finance.private_account(city)
    var player_ref := Finance.actor(w.player, true)
    var legs := [Finance.leg(payer, player_ref, 3.0, "probe")]
    var cash_before: float = w.player.cash
    assert(not Finance.settle(w, legs, {}, false))
    assert(not Finance.settle(w, legs + [[payer, player_ref, NAN, "bad"]]))
    assert(not Finance.settle(w, legs + [Finance.leg(Finance.private_account("unknown"), player_ref, 1.0, "bad")]))
    assert(w.city_private[city] == 0.0 and w.player.cash == cash_before)
    assert(Finance.settle(w, legs + legs))
    assert(w.city_private[city] == -6.0 and w.player.cash == cash_before + 6.0)

func _test_external_failure(w) -> void:
    var system = w._external_trade
    var latest: int = system.last_trade_day
    var failed := []
    var positions: Dictionary = w.city_private
    w.city_private = {}
    var observe := func(event):
        if event.status == "settlement_failed":
            failed.append(event)
    var untouched: Dictionary = w.stock.duplicate(true)
    for test_day in range(w.day + 1, w.day + 31):
        assert(system.start_day(test_day))
        var routes: Dictionary = system._route_remaining.duplicate()
        var markets: Dictionary = system._shared_remaining.duplicate()
        system.run_phase(test_day, "import", w.stock, w._external_transfer, observe)
        system.run_phase(test_day, "export", w.stock, w._external_transfer, observe)
        assert(system._route_remaining == routes and system._shared_remaining == markets)
        assert(w.stock == untouched)
        if not failed.is_empty():
            assert(system.last_trade_day < test_day and system.last_trade_day >= latest)
            break
    assert(not failed.is_empty() and w.city_private.is_empty())
    w.city_private = positions

func _test_market_rejection(w) -> void:
    var npc: Dictionary = w.traders[0]
    var dst: String = w.adj[npc.city][0]
    npc.enroute = true
    npc.dest = dst
    npc.cargo["PR002"] = 1
    var before: Dictionary = w._extract_save_state().duplicate(true)
    var positions: Dictionary = w.city_private
    w.city_private = {}
    w._arrive_and_trade(npc)
    w._tick_water_logistics()
    assert(w._extract_save_state() == before)
    w.city_private = positions
    npc.enroute = false
    npc.dest = ""
    npc.cargo.clear()

func _test_old_job() -> void:
    var w = _new_world("legacy")
    assert(not FileAccess.file_exists(w._slot_path(2)))
    w.step_one_day()
    var carrier := _first_job(w)
    assert(not carrier.is_empty())
    assert(w.save_to_slot(2), w.save_message)
    assert(w.load_from_slot(2), w.save_message)
    assert(w.finance_mode == "legacy" and w.city_private.is_empty())
    assert(w.begin_private_finance_experiment(0.0))
    w.finance_mode = "legacy"
    assert(w.finance_mode == "accounting")
    carrier = _first_job(w)
    var before: float = carrier.cash
    var reward: float = carrier.carrier_job.reserved_reward
    w.day = carrier.arrival_day
    assert(w._finish_carrier_leg(carrier))
    assert(carrier.cash == before + reward and not w._finish_carrier_leg(carrier))
    for position in w.city_private.values():
        assert(position == 0.0)
    w.free()

func _test_saved_commercial() -> void:
    var w = _new_world("accounting")
    assert(not FileAccess.file_exists(w._slot_path(1)))
    assert(w.start_economy_trace(false))
    w.step_one_day()
    var carrier := _first_job(w)
    assert(not carrier.is_empty())
    var job: Dictionary = carrier.carrier_job.duplicate()
    assert(Finance.valid_commercial_job(job))
    assert(w.city_private[job.payer_id] < 0.0)
    assert(w.save_to_slot(1), w.save_message)
    assert(w.save_to_slot(1), w.save_message)
    var position: Dictionary = w.city_private.duplicate()
    var original: String = FileAccess.get_file_as_string(w._slot_path(1))
    var path: String = w._slot_path(1)
    var invalid: Dictionary = w._make_save_payload()
    invalid.state.private_finance = invalid.state.private_finance.duplicate(true)
    invalid.state.private_finance.positions.erase(job.payer_id)
    assert(w._save.prepare(invalid, w._save_defaults, w._master, w.turns_per_day).is_empty())
    var valid: Dictionary = w._make_save_payload()
    w._master.city_ranks["fixture_new_city"] = 2
    var addition: Dictionary = w._save.prepare(valid, w._save_defaults, w._master, w.turns_per_day)
    assert(not addition.is_empty() and addition.finance.positions["fixture_new_city"] == 0.0)
    assert("fixture_new_city" in w._save.notice)
    w._master.city_ranks.erase("fixture_new_city")
    valid.meta.finance_model = "unknown"
    assert(w._save.prepare(valid, w._save_defaults, w._master, w.turns_per_day).is_empty())
    assert(not w.load_from_slot(3) and w._trace.active)
    assert(w.city_private == position)
    w.free()

    w = _new_world("legacy")
    assert(w.load_from_slot(1, true), w.save_message)
    assert(w.finance_mode == "accounting" and w.city_private == position)
    assert(FileAccess.get_file_as_string(path) == original)
    carrier = _first_job(w)
    assert(carrier.carrier_job == job)
    var src: String = job.source_city
    var dst: String = job.destination_city
    var pid: String = job.product_id
    var prior_cash: float = carrier.cash
    var prior_stock: float = w.stock[dst][pid].qty
    var prior_funds: float = w.cities[src].funds
    w.day = carrier.arrival_day
    w.price[src][pid] += 99.0
    carrier.carrier_job.reserved_goods += 1.0
    assert(not w._finish_carrier_leg(carrier))
    assert(w.stock[dst][pid].qty == prior_stock and w.city_private == position and carrier.cash == prior_cash)
    carrier.carrier_job = job.duplicate()
    assert(w._finish_carrier_leg(carrier))
    assert(w.stock[dst][pid].qty == prior_stock + job.quantity)
    assert(is_equal_approx(w.city_private[src], position[src] + job.goods_amount))
    assert(carrier.cash == prior_cash + job.reward and w.cities[src].funds == prior_funds)
    assert(not w._finish_carrier_leg(carrier))
    w.free()

func run() -> void:
    if not OS.has_environment("XDG_DATA_HOME") or DirAccess.dir_exists_absolute("user://saves"):
        push_error("Use an empty XDG_DATA_HOME.")
        quit(1)
        return
    var w = _new_world("accounting")
    _test_batch(w)
    _test_external_failure(w)
    _test_market_rejection(w)
    assert(w.start_economy_trace(false))
    _test_player(w)
    print("PENDING_TRACE=", ProjectSettings.globalize_path(w._trace.path))
    w.free()
    _test_old_job()
    _test_saved_commercial()
    print("PRIVATE_CASES_OK")
    quit()
