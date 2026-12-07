extends "res://others/tests/gom_c02c_a_master_regression.gd"

const Production = preload("res://scripts/production_system.gd")


func exercise_observer(master: RefCounted, day: int) -> void:
    var production := Production.new()
    var stock := {"RE0003": {"PR003": 10.0, "PR008": 10.0, "PR083": 10.0}}
    assert(production.configure(master, day, stock).ok)
    var normal := production.step_day(day)
    assert(normal.ok and normal.flows["RE0003"]["PR083"].processing_output > 0.0)
    var before := production.snapshot()
    assert(not production.step_day(day + 1, {"RE0003": {"PR081": 0}}).ok)
    assert(production.snapshot() == before)
    var original := JSON.stringify(before, "", true, true)
    assert(production.restore(master, JSON.parse_string(original)).ok)
    var next := production.step_day(day + 1)
    assert(next.ok)
    assert(production.configure(master, day, {}).ok)
    var shortage := production.step_day(day)
    assert(shortage.ok and shortage.recipes["RE0003:MILL:1"].input_fraction < 1.0)
