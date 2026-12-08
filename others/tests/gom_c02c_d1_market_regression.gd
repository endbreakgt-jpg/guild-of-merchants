extends "res://others/tests/gom_c02c_c_household_regression.gd"

const TrialWorld = preload("res://scripts/world.gd")


func exercise_observer(master: RefCounted, day: int) -> void:
    super.exercise_observer(master, day)
    var trial := TrialWorld.new()
    trial.external_trade_mode = "off"
    trial.finance_mode = "finite"
    assert(trial.select_economy_profile("economy_v1", {"start_day": day}).ok)
    root.add_child(trial)
    assert(trial.economy_profile_status().ok, str(trial.economy_profile_status()))
    var initial := trial.make_market_trial_checkpoint()
    assert(not trial.step_market_trial_day(day + 1, {}, false, "household").ok)
    assert(trial.make_market_trial_checkpoint() == initial)
    assert(trial.step_market_trial_day(day + 1, {}, false).ok)
    assert(trial.restore_market_trial_checkpoint(initial).ok)
    assert(trial.make_market_trial_checkpoint() == initial)
    trial.free()
