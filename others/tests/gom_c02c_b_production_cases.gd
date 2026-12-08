extends SceneTree

const Master = preload("res://scripts/economy_master.gd")
const Production = preload("res://scripts/production_system.gd")
const DAIRY := "RE0001:B_DAIRY"
const TOOL := DAIRY + ":PR057:maintenance"
const PARTS := DAIRY + ":PR088:maintenance"
const FEED := DAIRY + ":PR082:supplement"
const SALT := DAIRY + ":PR006:supplement"


class UnsupportedMaster extends Master:
    func snapshot() -> Dictionary:
        var data := super.snapshot()
        data.metadata.schema_version = 2
        return data


func _initialize() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 1)
    var fixtures := args[0]
    var master := load_master(fixtures.path_join("small"))
    supplement_cases(master)
    maintenance_cases(master)
    recipe_cases(master)
    reversed_cases(master, load_master(fixtures.path_join("reversed")))
    atomic_cases(master, fixtures)
    canonical_cases(load_master(Master.PROFILE_DIR))
    print("Production T1 cases complete")
    quit()


func load_master(path: String) -> Master:
    var master := Master.new()
    var result := master.load_profile(path)
    assert(result.ok, str(result))
    return master


func configured(master: Master, stock: Dictionary = {}) -> Production:
    var system := Production.new()
    var result := system.configure(master, 120, stock)
    assert(result.ok, str(result))
    return system


func tick(system: Production, day: int, incoming: Dictionary = {}) -> Dictionary:
    var result := system.step_day(day, incoming)
    assert(result.ok, str(result))
    return result


func near(actual: float, expected: float) -> void:
    assert(absf(actual - expected) <= 0.000000001, "%s != %s" % [actual, expected])


func quantity(system: Production, city: String, pid: String) -> float:
    return system.get_stock().get(city, {}).get(pid, 0.0)


func supplement_cases(master: Master) -> void:
    var system := configured(master)
    var day := tick(system, 120, {"RE0001": {"PR082": 0.075, "PR006": 0.005}})
    near(day.base[DAIRY].rate, 0.85)
    near(day.base[DAIRY].outputs.PR047, 0.5525)
    near(day.base[DAIRY].outputs.PR010, 0.0255)
    near(day.base[DAIRY].outputs.PR046, 0.051)
    near(day.base[DAIRY].outputs.PR071, 0.017)
    near(day.supplements[FEED].used, 0.075)
    near(day.supplements[SALT].used, 0.005)
    near(day.base["RE0003:B_SALT"].rate, 0.6)
    near(day.base["RE0001:B_FODDER"].rate, 1.0)
    near(day.base["RE0003:B_GRAIN"].outputs.PR003, 3.75)
    near(system.get_nominal_projection()["RE0003"].PR088.maintenance_daily, 0.02)

    day = tick(system, 121, {"RE0001": {"PR006": 0.01}})
    near(day.base[DAIRY].rate, 1.0)
    near(day.supplements[FEED].desired, 0.15)
    near(day.supplements[FEED].used, 0.15)
    day = tick(system, 122)
    near(day.base[DAIRY].outputs.PR047, 0.2275)
    near(day.supplements[FEED].desired, 0.075)
    near(day.supplements[FEED].used, 0.0)
    near(day.supplements[FEED].unused, 0.075)

    system = configured(master)
    day = tick(system, 120, {"RE0002": {"PR082": 0.115, "PR006": 0.01}})
    near(day.base[DAIRY].outputs.PR047, 0.455)
    near(day.supplements[FEED].used, 0.0) # Same-day fodder is unavailable.
    near(day.supplements["RE0002:B_DAIRY:PR082:supplement"].used, 0.075)
    near(day.supplements["RE0002:B_SHEEP:PR082:supplement"].used, 0.04)
    near(day.supplements["RE0002:B_DAIRY:PR006:supplement"].used, 0.005)
    near(day.base["RE0002:B_SHEEP"].outputs.PR002, 0.51)
    print("A-03/A-04 joint outputs, self-supply, scaling and supplement competition OK")


func maintenance_cases(master: Master) -> void:
    var system := configured(master)
    var day := tick(system, 120)
    assert(not day.maintenance[TOOL].cycle_started)
    near(day.maintenance[TOOL].used, 0.0)
    near(day.equipment[DAIRY], 1.0)
    tick(system, 121)
    day = tick(system, 122, {"RE0001": {"PR057": 0.05, "PR001": 1.0},
        "RE0002": {"PR057": 0.1}, "RE0003": {"PR001": 0.15, "PR033": 1.0}})
    near(day.equipment[DAIRY], 0.75)
    near(day.maintenance[TOOL].remaining, 0.05)
    near(day.maintenance[TOOL].nominal_daily, 0.1 / 3.0)
    near(day.maintenance["RE0002:B_DAIRY:PR057:maintenance"].used, 0.05)
    near(day.maintenance["RE0002:B_SHEEP:PR057:maintenance"].used, 0.05)
    near(day.recipes["RE0001:TOOL:1"].output, 1.0)
    near(day.maintenance["RE0003:MILL:PR001:maintenance"].used, 0.1)
    near(day.supplements["RE0003:B_SALT:PR001:supplement"].used, 0.05)
    near(day.recipes["RE0003:A:1"].output, 0.0)
    day = tick(system, 123)
    near(day.maintenance[TOOL].used, 0.05)
    near(day.equipment[DAIRY], 1.0)
    day = tick(system, 124)
    near(day.maintenance[TOOL].used, 0.0)
    assert(day.maintenance[PARTS].cycle_started and day.maintenance[PARTS].next_due_day == 129)
    near(day.equipment[DAIRY], 0.5)
    day = tick(system, 125, {"RE0001": {"PR088": 0.1}})
    near(day.equipment[DAIRY], 0.75)
    near(day.maintenance[TOOL].used, 0.1)
    near(day.maintenance[TOOL].expired, 0.0)
    day = tick(system, 126, {"RE0001": {"PR088": 0.1}})
    near(day.equipment[DAIRY], 1.0)

    system = configured(master)
    for d in range(120, 126):
        day = tick(system, d)
    near(day.maintenance[TOOL].expired, 0.1)
    near(day.maintenance[TOOL].desired, 0.1)
    near(day.maintenance[TOOL].remaining, 0.1)
    near(day.recipes["RE0003:MILL:1"].nominal, 2.0)
    near(day.recipes["RE0003:MILL:1"].desired, 1.0)
    print("A-05 maintenance phases, shared materials, recovery and expiry OK")


func recipe_cases(master: Master) -> void:
    var system := configured(master)
    var day := tick(system, 120, {"RE0002": {"PR001": 2.5}, "RE0003": {"PR002": 1.0, "PR061": 1.0}})
    var first: Dictionary = day.recipes["RE0002:A:1"]
    var second: Dictionary = day.recipes["RE0002:B:1"]
    near(first.inputs.PR001.allocated, 1.0)
    near(first.inputs.PR001.used, 0.0)
    near(first.inputs.PR001.unused, 1.0)
    near(first.output, 0.0)
    near(second.inputs.PR001.allocated, 1.5)
    near(second.output, 1.5)
    near(quantity(system, "RE0002", "PR001"), 1.0)
    near(day.recipes["RE0003:MULTI:1"].output, 0.8)
    near(day.recipes["RE0003:MULTI:2"].output, 0.2)
    near(day.recipes["RE0003:MILL:1"].output, 2.0)
    near(day.recipes["RE0003:BAKE:1"].output, 0.0)
    near(day.recipes["RE0003:LOOP1:1"].output, 1.0)
    near(day.recipes["RE0003:LOOP2:1"].output, 0.0)
    near(day.recipes["RE0001:TOOL:1"].output, 0.0) # RE0002 logs cannot cross cities.
    day = tick(system, 121, {"RE0002": {"PR001": 1.5, "PR033": 0.5}})
    near(day.recipes["RE0002:A:1"].output, 0.5)
    near(day.recipes["RE0002:A:1"].inputs.PR001.used, 0.5)
    near(day.recipes["RE0002:A:1"].inputs.PR033.used, 0.5)
    near(day.recipes["RE0003:BAKE:1"].output, 1.0)
    near(day.recipes["RE0003:LOOP1:1"].output, 0.0)
    near(day.recipes["RE0003:LOOP2:1"].output, 1.0)
    print("A-06/A-07 recipe ratios, fixed shares and processing boundary OK")


func reversed_cases(master: Master, reversed: Master) -> void:
    var left := configured(master, {"RE0001": {"PR082": 0.06, "PR006": 0.005}})
    var right := configured(reversed, {"RE0001": {"PR006": 0.005, "PR082": 0.06}})
    assert(left.get_nominal_projection() == right.get_nominal_projection())
    for day in range(120, 127):
        var a := tick(left, day, {"RE0002": {"PR001": 2.5, "PR033": 0.5}, "RE0001": {"PR057": 0.01}})
        var b := tick(right, day, {"RE0001": {"PR057": 0.01}, "RE0002": {"PR033": 0.5, "PR001": 2.5}})
        assert(left.snapshot() == right.snapshot() and a == b)
        if day in [120, 123, 124, 125]:
            var restored := Production.new()
            var json := JSON.stringify(right.snapshot(), "", true, true)
            assert(restored.restore(reversed, JSON.parse_string(json)).ok)
            var next := tick(restored, day + 1, {"RE0001": {"PR057": 0.03}})
            var uninterrupted := Production.new()
            assert(uninterrupted.restore(master, left.snapshot()).ok)
            equivalent(next, tick(uninterrupted, day + 1, {"RE0001": {"PR057": 0.03}}))
    print("A-07/A-09 reversed rows, identical fingerprint and cycle restore OK")


func equivalent(left: Variant, right: Variant) -> void:
    if left is Dictionary:
        assert(left.size() == right.size())
        for key in left:
            assert(right.has(key), str(key))
            equivalent(left[key], right[key])
    elif left is float:
        near(left, right)
    else:
        assert(left == right)


func atomic_cases(master: Master, fixtures: String) -> void:
    var system := Production.new()
    assert(not system.step_day(120).ok and system.snapshot().is_empty())
    assert(not system.configure(Master.new(), 120, {}).ok and system.snapshot().is_empty())
    system = configured(master)
    var initial := system.snapshot()
    var bad_master := UnsupportedMaster.new()
    assert(bad_master.load_profile(fixtures.path_join("small")).ok)
    assert(not system.configure(bad_master, 120, {}).ok and system.snapshot() == initial)
    for label in ["supplement", "overflow"]:
        var other := load_master(fixtures.path_join(label))
        assert(not system.configure(other, 120, {}).ok and system.snapshot() == initial, label)
    for stock in [
        {"RE9999": {}}, {"RE0001": []}, {"RE0001": {"PR999": 0}}, {"RE0001": {"PR081": 0}},
        {"RE0001": {"PR066": 0}}, {"RE0001": {"PR001": "1"}}, {"RE0001": {"PR001": true}},
        {"RE0001": {"PR001": NAN}}, {"RE0001": {"PR001": INF}}, {"RE0001": {"PR001": -1}}
    ]:
        assert(not system.configure(master, 120, stock).ok and system.snapshot() == initial)
        assert(not system.step_day(120, stock).ok and system.snapshot() == initial)
    assert(not system.configure(master, 120.25, {}).ok)
    for bad_day in [119, 121, 120.5, "120", NAN]:
        assert(not system.step_day(bad_day).ok and system.snapshot() == initial)
    var overflow := configured(master, {"RE0001": {"PR001": 1e308}})
    var before_overflow := overflow.snapshot()
    assert(not overflow.step_day(120, {"RE0001": {"PR001": 1e308}}).ok)
    assert(overflow.snapshot() == before_overflow)
    assert(not overflow.step_day(120, {"RE0002": {"PR001": 1e308}}).ok)
    assert(overflow.snapshot() == before_overflow)
    tick(overflow, 120)
    tick(system, 120)
    tick(system, 121)
    var result := tick(system, 122, {"RE0001": {"PR057": 0.02}})
    var before := system.snapshot()
    var different := load_master(fixtures.path_join("different"))
    assert(not system.restore(different, before).ok and system.snapshot() == before)
    for defect in ["schema", "profile", "policy", "catalog", "day", "missing", "extra", "next",
        "started", "quantity", "fulfilled", "days", "stock", "row", "unknown"]:
        var state := before.duplicate(true)
        match defect:
            "schema": state.schema_version = 2
            "profile": state.profile_schema = 3
            "policy": state.policy_id = "other"
            "catalog": state.catalog_fingerprint = "changed"
            "day": state.last_day = 122.25
            "missing": state.maintenance.erase(TOOL)
            "extra": state.maintenance["RE0001:UNKNOWN:PR057:maintenance"] = state.maintenance[TOOL]
            "next": state.maintenance[TOOL].next_due_day += 1
            "started": state.maintenance[TOOL].cycle_started = false
            "quantity": state.maintenance[TOOL].cycle_required = 0.6
            "fulfilled": state.maintenance[TOOL].cycle_fulfilled = 0.3
            "days": state.start_day = 124
            "stock": state.stock["RE0001"]["PR001"] = -0.01
            "row": state.maintenance[TOOL].unexpected = 1
            "unknown": state["unknown"] = 1
        assert(not system.restore(master, state).ok and system.snapshot() == before, defect)
    assert(system.restore(master, JSON.parse_string(JSON.stringify(before, "", true, true))).ok)
    var restored := system.snapshot()
    var stock := system.get_stock()
    stock["RE0001"].PR047 = 100
    var snapshot := system.snapshot()
    snapshot.maintenance[TOOL].cycle_fulfilled = 0.1
    result.maintenance[TOOL].cycle_fulfilled = 10.0
    result.flows["RE0001"].PR047.closing = 100.0
    var nominal := system.get_nominal_projection()
    nominal["RE0001"].PR047.base_output = 100.0
    assert(system.snapshot() == restored and system.get_nominal_projection()["RE0001"].PR047.base_output == 0.65)
    assert(configured(master).snapshot() == initial)
    assert(master.load_profile(fixtures.path_join("different")).ok)
    tick(system, 123)
    assert(system.snapshot().catalog_fingerprint == initial.catalog_fingerprint)
    assert(configured(master).snapshot().catalog_fingerprint != initial.catalog_fingerprint)
    print("A-08/A-09 transactional validation, copy and catalog pinning OK")


func canonical_cases(master: Master) -> void:
    var system := configured(master)
    var day := tick(system, 120)
    assert(day.base.size() == 84 and day.equipment.size() == 159 and day.recipes.size() == 97)
    near(day.recipes["RE0004:SOAP:1"].share_pct, 100.0)
    near(day.recipes["RE0004:SOAP:2"].nominal, 0.0)
    near(day.recipes["RE0013:SOAP:1"].share_pct, 62.5)
    near(day.recipes["RE0013:SOAP:2"].share_pct, 37.5)
    near(day.recipes["RE0016:SMITH:1"].share_pct, 80.0)
    near(day.recipes["RE0016:SMITH:2"].share_pct, 20.0)
    for row in day.maintenance.values():
        assert(row.next_due_day == 149 and not row.cycle_started)
    print("A-01/A-02/A-06 canonical placements, shares and first deadline OK")
