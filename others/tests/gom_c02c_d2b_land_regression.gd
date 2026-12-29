extends "res://others/tests/gom_c02c_d2a_price_regression.gd"


func exercise_observer(master: RefCounted, day: int) -> void:
    super.exercise_observer(master, day)
    var trial := TrialWorld.new()
    trial.external_trade_mode = "off"
    trial.finance_mode = "finite"
    assert(trial.select_economy_profile("economy_v1", {"start_day": day, "price_policy": "local_v1",
        "land_policy": "mixed_relay_v1"}).ok)
    root.add_child(trial)
    assert(trial.economy_profile_status().ok)
    var initial := trial.make_market_trial_checkpoint_json()
    assert(not trial.step_land_trial_day(day + 1, "off", "land_after_core").ok)
    assert(trial.restore_market_trial_checkpoint_json(initial).ok)
    assert(trial.step_land_trial_day(day + 1, "off").ok)
    assert(trial.restore_market_trial_checkpoint_json(initial).ok)
    trial.free()
