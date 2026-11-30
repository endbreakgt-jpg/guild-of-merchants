extends SceneTree

const Finance = preload("res://scripts/finance_system.gd")

func _initialize() -> void:
    call_deferred("run")

func _check_api() -> void:
    var wallet := {"cash":10.0}
    var receiver := {"funds":0.0}
    var source := Finance.account("player", "P0")
    var dest := Finance.public_account("new_city")
    var valid_leg := Finance.leg(source, dest, 3.0, "fixture")
    assert(not Finance.apply([Finance.write(wallet, "cash", -3.0), Finance.write({}, "funds", 3.0)], [valid_leg]))
    assert(not Finance.apply([Finance.write(wallet, "cash", -3.0)], [[source, dest, NAN, "fixture"]]))
    assert(not Finance.apply([Finance.write(wallet, "cash", -3.0)], [[source, dest, -3.0, "fixture"]]))
    assert(not Finance.apply([Finance.write(wallet, "cash", -3.0)], [[source, ["missing", "x", ""], 3.0, "fixture"]]))
    assert(not Finance.apply([Finance.write(wallet, "cash", -11.0)], [valid_leg]))
    assert(wallet.cash == 10.0 and receiver.funds == 0.0)
    assert(Finance.apply([Finance.write(wallet, "cash", -3.0), Finance.write(receiver, "funds", 3.0)], [valid_leg]))
    assert(wallet.cash == 7.0 and receiver.funds == 3.0)
    var added := {"player":{"id":"P0","cash":7.0}, "cities":{"new_city":receiver},
        "traders":[{"id":"new_carrier","cash":40.0,"enroute":false}]}
    var balances := Finance.snapshot(added)
    assert(balances.size() == 4 and balances[Finance.account("npc", "new_carrier")] == 40.0)
    assert(balances[source] == 7.0 and balances[dest] == 3.0)
    var unknown := Finance.leg(source, Finance.public_account("missing"), 3.0, "fixture")
    assert(not Finance.apply([Finance.write(wallet, "cash", -3.0)], [unknown], false, added))
    assert(wallet.cash == 7.0)

func run() -> void:
    if not OS.has_environment("XDG_DATA_HOME") or DirAccess.dir_exists_absolute("user://exports"):
        push_error("Use an empty, isolated XDG_DATA_HOME for this fixture.")
        quit(1)
        return
    _check_api()
    var w = load("res://scenes/world.tscn").instantiate()
    for child in w.get_children():
        child.free()
    root.add_child(w)
    await process_frame
    assert(not FileAccess.file_exists(w._slot_path(1)) and not FileAccess.file_exists(w._slot_path(1) + ".bak"))
    seed(40401)
    w.init_traders()
    w._weather_init_forecast()
    w.use_event_dice = false
    w.enable_travel_events = false
    w.enable_stalls = true
    w.enable_fairs = true
    w.stall_base_rate = 12.0
    w.stall_fee_per_day = 40.0
    var city: String = w.player.city
    var pid := "PR002"
    w.fair_schedule[city] = [{"start":w.day,"fee":5.0,"duration":3,"boost":2.0}]
    assert(w.start_economy_trace(false))

    var balance: float = w.player.cash
    var ask: float = w.get_ask_price(city, pid)
    assert(w.player_buy(pid, 4))
    assert(is_equal_approx(w.player.cash, balance - 4.0 * ask))
    balance = w.player.cash
    var bid: float = w.get_bid_price(city, pid)
    var tax: float = bid * w.get_trade_tax_rate(city)
    var funds: float = w.cities[city].funds
    assert(w.player_sell(pid, 1))
    assert(is_equal_approx(w.player.cash, balance + bid - tax))
    assert(is_equal_approx(w.cities[city].funds, funds + tax))

    balance = w.player.cash
    assert(not w.pay_rumor(INF))
    assert(not w.pay_rumor(-1))
    assert(not w.pay_maintenance(balance + 1.0))
    assert(w.player.cash == balance)
    assert(w.pay_rumor(2.0) and w.pay_maintenance(1.0) and w.join_fair(city))
    assert(is_equal_approx(w.player.cash, balance - 8))
    assert(w.apply_escort_offer_selection([{"base_fee":9.0}]))

    var contract := {"id":"finance_fixture", "state":"active", "kind":"deliver",
        "to":city, "pid":pid, "qty":20, "deadline_day":w.day + 1, "reward_cash":42.0}
    w._contracts_active.append(contract)
    balance = w.player.cash
    w.contracts_try_auto_deliver_at(city)
    assert(w.player.cash == balance and contract.state == "active")
    contract.qty = 1
    w.contracts_try_auto_deliver_at(city)
    assert(is_equal_approx(w.player.cash, balance + 42) and contract.state == "done")
    w.contracts_try_auto_deliver_at(city)
    assert(is_equal_approx(w.player.cash, balance + 42))

    w._contracts_active.pop_back()
    assert(w.consign(city, pid, 1))
    balance = w.player.cash
    var treasury: float = w.cities[city].get("treasury", 0.0)
    w.step_one_day()
    assert(w.player.cash < balance)
    assert(w.cities[city].treasury > treasury)
    assert(w.save_to_slot(1), w.save_message)
    assert(w.save_to_slot(1), w.save_message)
    var before: String = JSON.stringify(w._extract_save_state(), "", true, true)
    var meta = w._save.read(w._slot_path(1)).meta
    assert(meta.get("game_version") == "0.4.0-dev.3" and meta.get("master_revision") == 3)
    assert(not w.load_from_slot(2) and w._trace.active)
    assert(JSON.stringify(w._extract_save_state(), "", true, true) == before)
    assert(w.pay_rumor(1.0))
    assert(w.load_from_slot(1), w.save_message)
    assert(JSON.stringify(w._extract_save_state(), "", true, true) == before)
    assert(not w._trace.active and w._trace.meta.end_reason == "load")
    print("INTERVENTION_PATH=", ProjectSettings.globalize_path(w._trace.path))
    assert(w.load_from_slot(1, true), w.save_message)
    assert(JSON.stringify(w._extract_save_state(), "", true, true) == before)

    # Starting in mid-journey retains real escrow and records a partial quote.
    assert(w.start_economy_trace(false))
    assert(w.player_move(w.adj[city][0], 1))
    for i in range(15):
        w.step_one_day()
    assert(not w.player.enroute)
    assert(w.stop_economy_trace())
    print("MOVEMENT_PATH=", ProjectSettings.globalize_path(w._trace.path))
    var exports := ProjectSettings.globalize_path("user://exports")
    assert(DirAccess.rename_absolute(exports, exports + ".previous") == OK)
    var blocked := FileAccess.open(exports, FileAccess.WRITE)
    assert(blocked != null)
    blocked.close()
    assert(not w.start_economy_trace(false))
    var final_day: int = w.day
    w.step_one_day()
    assert(w.day == final_day + 1)
    assert(DirAccess.remove_absolute(exports) == OK)
    assert(DirAccess.rename_absolute(exports + ".previous", exports) == OK)
    print("INTERVENTION_OK")
    quit()
