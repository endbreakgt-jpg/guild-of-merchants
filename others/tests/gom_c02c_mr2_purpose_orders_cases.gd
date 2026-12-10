extends "res://others/tests/gom_c02c_d1_market_run.gd"

const Demand = preload("res://scripts/purpose_order_demand.gd")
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
    world.free()
    quit()
