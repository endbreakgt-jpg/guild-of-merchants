extends "res://others/tests/gom_c02c_d1_market_run.gd"

const Demand = preload("res://scripts/purpose_order_demand.gd")
const Forecast = preload("res://scripts/purpose_order_forecast.gd")
const PROFILE := {"start_day": START, "price_policy": "local_v1", "market_reconstruction_mode": Demand.MODE}


func run() -> void:
    var world := make_world(PROFILE)
    var core = world._market_trial
    var plan := Demand.new(core.get_catalog().products, core.get_nominal())
    var before := world.make_market_trial_checkpoint_json()
    var view := plan.snapshot(START, core._production, core._household, core._services,
        world.price, core._purpose, 90)
    assert(view.ok, str(view))
    assert(not view.demand.RE0001.PR003.is_empty() and core._purpose.priority.size() == 82)
    assert(view.demand.RE0001.PR003.has("household"))
    assert(Demand.account("RE0001", "public") == ["city_public", "RE0001", "funds"])
    assert(Demand.account("RE0001", "industry:X") == ["city_private", "RE0001", ""])
    assert(plan.window("PR005") == 2 and plan.window("PR003") == 10)
    assert(Demand.suppression(0, 2, 5) == 1.0 and Demand.suppression(10, 2, 5) == 1.0)
    assert(Demand.suppression(15, 2, 5) == 0.5 and Demand.suppression(20, 2, 5) == 0.0)
    assert(Demand.suppression(21, 2, 5) == 0.0 and Demand.suppression(100, 0, 5) == 1.0)
    assert(not world.player_buy("PR003", 1) and not world.player_move("RE0002"))
    assert(not world.prepare_market_trial_day(120, {"RE0001": {"PR003": 1.0}}).ok)
    assert(world.make_market_trial_checkpoint_json() == before)
    print("MR-2 U1 demand, periods, account and suppression OK")
    forecast_cases()
    world.free()
    quit()

func forecast_cases() -> void:
    var lifestyle := {"household": [{"stage": 3, "offset": 0, "nominal": 0.8, "qty": 0.8, "reason": "household"}]}
    var result := Forecast.project(lifestyle, "H", {"assigned": {"household": 1.0}}, [0.2, 0.2],
        [], 119, 3, 5, false, {})
    assert(absf(result.household.raw - 3.8) <= 1e-9 and result.household.qty == 3)
    var competing := {"household": [{"stage": 3, "offset": 1, "nominal": 8.0, "qty": 8.0, "reason": "household"}],
        "industry:salt": [{"stage": 2, "offset": 1, "nominal": 6.0, "qty": 6.0, "reason": "processing"}]}
    var salt := Forecast.project(competing, "HI", {}, [10.0, 0.0], [], 119, 1, 1, true, {})
    assert(salt.household.local == 8.0 and salt["industry:salt"].local == 2.0)
    assert(salt.household.qty == 0 and salt["industry:salt"].qty == 4)
    var received := Forecast.project(lifestyle, "H", {}, [0.0, 0.0],
        [{"eta": 120, "purpose": "household", "remaining": 2}], 119, 1, 2, true, {})
    assert(received.household.lead_deficit == 0.8 and absf(received.household.arrivals - 1.6) <= 1e-9)
    var slow := {"public": [{"stage": 4, "offset": 0, "nominal": 0.02, "qty": 0.02, "reason": "service"}]}
    assert(Forecast.project(slow, "P", {}, [0.0, 0.0], [], 119, 5, 21, false, {}).public.small_lot)
    assert(not Forecast.project(slow, "P", {}, [0.0, 0.0], [], 119, 5, 21, true, {}).public.small_lot)
    var route := Forecast.new()
    assert(route.configure({"cities": {"a": {}, "b": {}, "c": {}, "d": {}}, "routes": [
        {"from": "a", "to": "b", "days": 2}, {"from": "b", "to": "c", "days": 3}]}))
    var sources := {"a": {"units": 9, "structural": true}, "c": {"units": 4, "structural": true},
        "d": {"units": 5, "structural": true}}
    var source := route.source_for("a", sources, 8, false)
    assert(source.city == "c" and source.lead == 6 and source.remote_units == 4 and source.blocked_units == 5)
    assert(route.source_for("a", sources, 31, false).kind == "unknown")
    print("MR-2 U2 allocation, dated receipts, restock, small lots and roads OK")
