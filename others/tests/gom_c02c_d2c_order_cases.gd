extends "res://others/tests/gom_c02c_d1_market_run.gd"

const Comparison = preload("res://scripts/land_order_comparison.gd")
const SETTINGS := {"start_day": 119, "price_policy": "local_v1", "land_policy": "mixed_relay_v1",
    "order_quantity_policy": "reorder_lot_v1"}


func fixture(algorithm: Comparison, demand: float, supply: float, target: float, stock: float, h: int,
        L: int, planned: Dictionary = {}, demands: Dictionary = {}) -> Dictionary:
    var row := {"T": target, "N": maxf(0.0, (demand - supply) * h), "h": h, "stock": stock,
        "incoming_confirmed": planned.get("confirmed", 0), "incoming_provisional": planned.get("provisional", 0)}
    row["incoming_total"] = row.incoming_confirmed + row.incoming_provisional
    var profile := {"day": 120, "horizon": 90, "daily_demand": demand, "daily_supply": supply,
        "maintenance": demands, "repayment": {}}
    row["comparison"] = algorithm.controls(row, profile, {"L": L}).data
    algorithm.update(row, planned)
    return row


func run() -> void:
    seed(40401)
    var settings := SETTINGS.duplicate()
    var guard := WorldScript.new()
    guard.finance_mode = "finite"
    for overrides in [{"order_quantity_policy": "invalid"}, {"arrival_policy": "invalid"},
        {"land_policy": "off"}, {"arrival_policy": "legacy_total", "order_quantity_policy": "durable90_v1"}]:
        assert(not guard.select_economy_profile("economy_v1", settings.merged(overrides, true)).ok)
        assert(guard._market_trial_options.is_empty())
    guard.free()
    var world := make_world(settings)
    var comparison: Comparison = world._land.comparison
    var lead_fixture := {}
    for city in world.cities:
        lead_fixture[city] = {"PR001": {"h": 5, "S": 0.0, "P": 0.0, "stock": 0.0,
            "registered": false, "acceptance_target": 0.0}}
    lead_fixture.RE0008.PR001.merge({"stock": 2.0, "registered": true}, true)
    var path: Dictionary = world.compute_path("RE0008", "RE0001")
    assert(path.path.size() > 2)
    var lead := comparison.lead_time(world, lead_fixture, "RE0001", "PR001")
    assert(lead.kind == "stock" and lead.source == "RE0008" and lead.days == path.days and lead.L == path.days + 1)
    lead_fixture.RE0008.PR001.merge({"stock": 0.0, "S": 2.0}, true)
    assert(comparison.lead_time(world, lead_fixture, "RE0001", "PR001").kind == "structural")
    lead_fixture.RE0008.PR001.registered = false
    assert(comparison.lead_time(world, lead_fixture, "RE0001", "PR001").kind == "unknown")
    var control := fixture(comparison, 0.03, 0, 0.3, 0.15, 5, 5)
    assert(is_equal_approx(control.comparison.ROP, 0.18))
    assert(is_equal_approx(control.comparison.U, 0.33) and is_equal_approx(control.additional_need, 0.18))
    assert(control.buy_floor == 0 and control.buy_qty == 1 and control.source_protection_target == 1.0)
    assert(fixture(comparison, .03, 0, .3, 1.15, 5, 5).sell_floor == 0)
    assert(fixture(comparison, .03, 0, .3, 1.0, 5, 5).buy_qty == 0)
    assert(fixture(comparison, .03, .04, .3, .01, 5, 5).buy_qty == 0)
    assert(fixture(comparison, .2, 0, .4, .5, 5, 3).buy_qty == 1)
    var fresh := fixture(comparison, .6, 0, .4, .4, 2, 3)
    assert(fresh.buy_qty == 2 and not fresh.comparison.lot_eligible)
    var delayed := fixture(comparison, .2, 0, .4, .15, 5, 3, {"confirmed": 1, "dated": {"126": 1}})
    assert(delayed.comparison.decision.raw_need > delayed.additional_need and delayed.buy_qty == 0)
    var outside := fixture(comparison, .2, 0, .4, .15, 5, 3, {"confirmed": 1, "dated": {"127": 1}})
    assert(outside.comparison.decision.outside_window == 1 and outside.buy_qty == 1)
    var provisional := fixture(comparison, .03, 0, .3, .15, 5, 5, {"provisional": 1})
    assert(provisional.buy_qty == 1)
    var unknown := fixture(comparison, .03, 0, .3, .15, 5, 5, {"confirmed": 1, "unknown": 1})
    assert(unknown.buy_qty == 0 and unknown.comparison.decision.unknown_or_overdue == 1)
    var same_day_core := fixture(comparison, .2, 0, .4, .15, 5, 3, {"confirmed": 1, "dated": {"121": 1}})
    assert(same_day_core.comparison.decision.reached and same_day_core.buy_qty == 0)
    var arriving_today := fixture(comparison, .4, 0, .4, .1, 5, 3, {"confirmed": 1, "dated": {"120": 1}})
    var truly_overdue := fixture(comparison, .4, 0, .4, .1, 5, 3, {"confirmed": 1, "dated": {"119": 1}})
    assert(arriving_today.comparison.decision.today_ending == 1)
    assert(arriving_today.comparison.decision.unknown_or_overdue == 0)
    assert(truly_overdue.comparison.decision.unknown_or_overdue == 1)
    assert(is_equal_approx(truly_overdue.comparison.decision.raw_need - arriving_today.comparison.decision.raw_need, 1.0))
    assert(is_equal_approx(truly_overdue.comparison.decision.end_cap, arriving_today.comparison.decision.end_cap))
    var net_before_event := fixture(comparison, 0, .1, 1, 0, 5, 3, {}, {"3": .4})
    assert(is_equal_approx(net_before_event.comparison.ROP, .1))
    var legacy_eta := Comparison.new(world, "reorder_lot_v1", "legacy_total")
    assert(fixture(legacy_eta, .03, 0, .3, .15, 5, 5, {"provisional": 1}).buy_qty == 0)
    var thirty := Comparison.new(world, "durable30_v1", "policy_default")
    var ninety := Comparison.new(world, "durable90_v1", "policy_default")
    assert(fixture(thirty, .03, 0, .3, .15, 5, 0).buy_qty == 0)
    assert(fixture(ninety, .03, 0, .3, .15, 5, 0).buy_qty == 1)
    assert(fixture(ninety, .03, 0, .3, .15, 2, 0).buy_qty == 0)
    assert(fixture(thirty, 1.01 / 5, 0, 0, 0, 5, 0).buy_qty == 1)
    assert(fixture(thirty, 1.0 / 5, 0, 0, 0, 5, 0).buy_qty == 1)
    assert(fixture(thirty, .99 / 5, 0, 0, 0, 5, 0).buy_floor == 0)
    print("A-01/A-02/A-04/A-05 decision fixtures OK")

    for day in range(120, 129):
        assert(world.step_land_trial_day(day, "off").ok)
    var saved := world.make_market_trial_checkpoint()
    var exact := world.make_market_trial_checkpoint_json()
    var date_input: Dictionary = world._market_trial.land_dated_requirements(128, world.price, comparison.horizon)
    assert(date_input.ok)
    assert(world.make_market_trial_checkpoint_json() == exact)
    var quote := world.get_logistics_demand("RE0001", "PR001")
    quote.comparison.profile.day = 999
    assert(world.make_market_trial_checkpoint_json() == exact)
    seed(123)
    assert(world._land.project(world).ok)
    var next_rng := randi()
    seed(123)
    assert(next_rng == randi())
    # Reprojecting after land may change the observed forecast, so compare
    # core and physical ledgers separately from the stored pre-land basis.
    var after := world.make_market_trial_checkpoint()
    for field in ["core", "orders", "actors", "warehouse", "next_job_id", "search", "waits"]:
        assert(after[field] == saved[field])
    var restored := make_world(settings)
    var accepted := restored.restore_market_trial_checkpoint_json(exact)
    assert(accepted.ok, str(accepted))
    assert(restored.make_market_trial_checkpoint() == saved)
    for key in ["profile", "lead", "decision"]:
        var broken := saved.duplicate(true)
        broken.forecast.RE0001.PR001.comparison[key] = {"invalid": true}
        assert(not restored.restore_market_trial_checkpoint(broken).ok)
        assert(restored.make_market_trial_checkpoint() == saved)
    for overrides in [{}, {"arrival_policy": "legacy_total"}]:
        var altered := settings.merged(overrides, true)
        if overrides.is_empty():
            altered.erase("order_quantity_policy")
        var different := make_world(altered)
        assert(not different.restore_market_trial_checkpoint(saved).ok)
        different.free()
    assert(world.restore_market_trial_checkpoint(saved).ok)
    assert(world.step_land_trial_day(129, "off").ok and restored.step_land_trial_day(129, "detail").ok)
    assert(world.make_market_trial_checkpoint() == restored.make_market_trial_checkpoint())
    print("A-03/A-06/A-07/A-09 real projection, save rejection, continuation/level identity OK")
    restored.free()
    world.free()
    quit()
