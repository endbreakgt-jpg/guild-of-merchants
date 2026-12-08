extends "res://others/tests/gom_c02c_b_production_regression.gd"

const Household = preload("res://scripts/household_demand_system.gd")
const PROFILE := "res://data/economy_v1/household/"


func exercise_observer(master: RefCounted, day: int) -> void:
    super.exercise_observer(master, day)
    var system := Household.new()
    var config := system.configure(master, PROFILE, day)
    assert(config.ok, str(config))
    var normal := system.step_day(day, system.get_nominal_projection())
    assert(normal.ok, str(normal))
    var shortage := system.step_day(day + 1, {}, {"RE0001": {"PR076": 130.0}})
    assert(shortage.ok and not system.snapshot().deferred.is_empty())
    var before := system.snapshot()
    assert(not system.step_day(day + 2, {"RE0001": {"PR081": 0}}).ok)
    assert(system.snapshot() == before)
    var packed := JSON.stringify(before, "", true, true)
    assert(system.restore(master, PROFILE, JSON.parse_string(packed)).ok)
    assert(system.step_day(day + 2, {}).ok and not system.snapshot().has("stock"))
