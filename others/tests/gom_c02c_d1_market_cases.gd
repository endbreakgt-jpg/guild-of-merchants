extends SceneTree

const WorldScript = preload("res://scripts/world.gd")
const Master = preload("res://scripts/economy_master.gd")
const Production = preload("res://scripts/production_system.gd")
const Household = preload("res://scripts/household_demand_system.gd")
const SAMPLE_CITY := "RE0001"
const SAMPLE_PRODUCT := "PR001"


func _initialize() -> void:
    call_deferred("run")


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 1 and OS.has_environment("XDG_DATA_HOME"))
    var world := configured()
    startup_cases(world, args[0])
    compare_components(world)
    atomic_cases(world)
    checkpoint_cases(world, args[0])
    world.free()
    print("D-1 T1 cases complete")
    quit()


func configured(options: Dictionary = {}, ready: bool = true) -> WorldScript:
    var world := WorldScript.new()
    world.external_trade_mode = "off"
    world.finance_mode = "finite"
    var config := world.select_economy_profile("economy_v1", {"start_day": 119}.merged(options))
    assert(config.ok, str(config))
    root.add_child(world)
    assert(world.economy_profile_status().ok == ready, str(world.economy_profile_status()))
    return world


func near(a: float, b: float) -> void:
    assert(absf(a - b) <= 1e-9, "%s != %s" % [a, b])


func startup_cases(world: WorldScript, fixture_dir: String) -> void:
    var authored = load("res://scenes/world.tscn").instantiate()
    authored.external_trade_mode = "off"
    assert(not authored.select_economy_profile("economy_v1").ok)
    authored.free()
    var unconfigured := WorldScript.new()
    assert(not unconfigured.select_economy_profile("unknown").ok)
    assert(not unconfigured.select_economy_profile("economy_v1").ok)
    unconfigured.external_trade_mode = "off"
    assert(not unconfigured.select_economy_profile("economy_v1", {"schedule": "unknown"}).ok)
    unconfigured.finance_mode = "accounting"
    assert(not unconfigured.select_economy_profile("economy_v1").ok)
    unconfigured.free()
    var missing := configured({"master_dir": fixture_dir.path_join("missing")}, false)
    assert(missing.products.is_empty() and not missing.step_market_trial_day(120).ok)
    missing.step_one_day()
    assert(missing.day != 120 and missing.stock.is_empty())
    missing.free()
    var invalid := configured({"service_dir": fixture_dir.path_join("invalid-service")}, false)
    assert(invalid.make_market_trial_checkpoint().is_empty() and invalid.products.is_empty())
    invalid.free()
    assert(world.economy_profile_status().profile == "economy_v1")
    assert(not world.select_economy_profile("legacy").ok and world._timer == null and not world.has_node("Story"))
    var before := world.make_market_trial_checkpoint()
    assert(world.get_market_trial_catalog().products.size() == 93 and world.products.size() == 82)
    assert(world.get_market_trial_nominal().size() == 24 and not world.products.has("PR081"))
    assert(world.traders.is_empty() and world.water_routes.is_empty())
    assert(world.get_order_state().get("orders", {}).is_empty() and world.get_warehouse_state().entries.is_empty())
    assert(not world.save_to_slot(54) and not world.load_from_slot(54) and world.get_slot_summary(54).status == "unsupported")
    assert(not world.start_economy_trace())
    world.resume()
    assert(world.is_paused())
    world.step_one_turn()
    world.step_one_day()
    world.finalize_day()
    world.update_prices()
    world.load_data()
    world.init_traders()
    world._add_stock_inflow(SAMPLE_CITY, SAMPLE_PRODUCT, 200.0)
    assert(not world.player_buy(SAMPLE_PRODUCT, 1) and not world.player_sell(SAMPLE_PRODUCT, 1) and not world.player_move("RE0002"))
    assert(not world.place_player_for_story("RE0002") and not world.consign(SAMPLE_CITY, SAMPLE_PRODUCT, 1))
    assert(world.make_market_trial_checkpoint() == before and world.traders.is_empty())
    assert(world.get_mid_price("RE0001", "PR063") == world.products.PR063.base)
    assert(not world.stock.RE0001.has("PR063"))
    print("A-01/A-04 sandbox entry, rejection and legacy guards OK")


func compare_components(world: WorldScript) -> void:
    var master := Master.new()
    assert(master.load_profile().ok)
    var state := world.make_market_trial_checkpoint()
    var stock := {}
    for cid in state.stock:
        stock[cid] = {}
        for pid in state.stock[cid]:
            stock[cid][pid] = state.stock[cid][pid].qty
    var b := Production.new()
    assert(b.configure_market(master, 120, "phased_v1").ok)
    var base_before := b.snapshot()
    var production := b.prepare_market_day(120, stock)
    assert(production.ok and b.snapshot() == base_before and not production.candidate.snapshot().has("stock"))
    var c := Household.new()
    assert(c.configure(master, "res://data/economy_v1/household/", 120).ok)
    var household_before := c.snapshot()
    var household := c.prepare_market_day(120, production.report.closing_stock, state.price)
    assert(household.ok and c.snapshot() == household_before)
    assert(world.step_market_trial_day(120).ok)
    var after := world.make_market_trial_checkpoint()
    assert(production.candidate.snapshot() == after.production and household.candidate.snapshot() == after.household)
    var due := {}
    for key in state.production.maintenance:
        var row: Dictionary = state.production.maintenance[key]
        due[key.get_slice(":", 0) + ":" + key.get_slice(":", 1)] = row.next_due_day
    var frequencies := {}
    for first_day in due.values():
        frequencies[first_day] = frequencies.get(first_day, 0) + 1
    assert(state.production.maintenance.size() == 235 and due.size() == 151 and frequencies.size() == 30)
    for count in frequencies.values():
        assert(count in [5, 6])
    print("A-04/A-05 simultaneous component preparation, first maintenance phases OK")


func atomic_cases(world: WorldScript) -> void:
    var before := world.make_market_trial_checkpoint()
    var updates := [0]
    world.world_updated.connect(func(): updates[0] += 1)
    seed(14711)
    var expected := randi()
    seed(14711)
    for failure in ["production", "household", "service", "commit"]:
        var result := world.step_market_trial_day(121, {}, true, failure)
        assert(not result.ok and result.error.begins_with("injected"))
        assert(world.make_market_trial_checkpoint() == before and updates[0] == 0)
    for wrong in [119, 120, 122, 121.5, "121"]:
        assert(not world.step_market_trial_day(wrong).ok)
    for incoming in [{"RE9999": {}}, {"RE0001": {"PR081": 1}}, {"RE0001": {"PR063": 0}},
        {"RE0001": {"PR001": NAN}}, {"RE0001": {"PR001": INF}}, {"RE0001": {"PR001": -1}}]:
        assert(not world.step_market_trial_day(121, incoming).ok)
    assert(world.make_market_trial_checkpoint() == before and updates[0] == 0)
    var trial := world.prepare_market_trial_day(121)
    assert(trial.ok)
    world.stock.RE0001.PR001.qty += 2.0
    assert(not world.commit_market_trial_day(trial.ticket).ok)
    world.stock = before.stock.duplicate(true)
    world.price.RE0001.PR001 = -1.0
    assert(not world.step_market_trial_day(121).ok)
    world.price = before.price.duplicate(true)
    world.stock.RE0001.PR001.qty = NAN
    assert(not world.step_market_trial_day(121).ok)
    world.stock = before.stock.duplicate(true)
    var old := world.prepare_market_trial_day(121)
    var latest := world.prepare_market_trial_day(121, {"RE0001": {"PR001": 0.3}})
    assert(old.ok and latest.ok and not world.commit_market_trial_day(old.ticket).ok)
    assert(not world.commit_market_trial_day(RefCounted.new()).ok)
    var report := world.commit_market_trial_day(latest.ticket)
    assert(report.ok and updates[0] == 1)
    near(report.flows.RE0001.PR001.incoming, 0.3)
    assert(not world.commit_market_trial_day(latest.ticket).ok and updates[0] == 1)
    assert(randi() == expected)
    var copy := world.make_market_trial_checkpoint()
    copy.stock.RE0001.PR001.qty = 10000.0
    report.flows.RE0001.PR001.closing = 50000.0
    assert(world.stock.RE0001.PR001.qty < 100.0)
    print("A-06/A-08 transaction rollback, stale tickets, quantities, RNG and signals OK")


func checkpoint_cases(world: WorldScript, fixture_dir: String) -> void:
    var reversed := configured({"master_dir": fixture_dir.path_join("master"),
        "household_dir": fixture_dir.path_join("household"), "service_dir": fixture_dir.path_join("master")})
    var equivalent_world := configured()
    assert(equivalent_world.make_market_trial_checkpoint() == reversed.make_market_trial_checkpoint())
    var before := world.make_market_trial_checkpoint()
    var original := configured()
    original.price.RE0001.PR001 = 1.0
    original.city_private.RE0001 -= 1.0
    var restored := original.restore_market_trial_checkpoint_json(world.make_market_trial_checkpoint_json())
    assert(restored.ok, str(restored))
    assert(original.make_market_trial_checkpoint() == before)
    assert(not original.restore_market_trial_checkpoint_json("{ broken").ok)
    assert(original.make_market_trial_checkpoint() == before)
    var copy := original.make_market_trial_checkpoint()
    assert(copy.day == 121 and not copy.production.has("stock"))
    for invalid in ["profile", "fingerprint", "day", "schedule", "stock", "period", "household", "funds", "extra"]:
        var bad := before.duplicate(true)
        match invalid:
            "profile": bad.profile = "legacy"
            "fingerprint": bad.fingerprint = "unknown"
            "day": bad.day += 1
            "schedule": bad.schedule = "synchronized_v1"
            "stock": bad.stock.RE0001.PR001.target = -1
            "period": bad.production.maintenance.values()[0].next_due_day += 1
            "household": bad.household.deferred["STOCK"] = 1.0
            "funds": bad.funds.private.RE0001 += 1.0
            "extra": bad["legacy"] = {}
        assert(not world.restore_market_trial_checkpoint(bad).ok and world.make_market_trial_checkpoint() == before, invalid)
    # Regression: depleted candidates used to keep receiving positive residue
    # past the round bound on the natural standard run at Day 175.
    for d in range(120, 176):
        var result := equivalent_world.step_market_trial_day(d, {}, false)
        assert(result.ok, "Day %s: %s" % [d, result])
    original.free()
    reversed.free()
    equivalent_world.free()
    print("A-05/A-07 stable schedule, independent restoration and depleted-candidate regression OK")
