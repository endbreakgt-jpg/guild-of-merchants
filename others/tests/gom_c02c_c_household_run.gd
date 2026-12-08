extends SceneTree

const Master = preload("res://scripts/economy_master.gd")
const Household = preload("res://scripts/household_demand_system.gd")
const START := 120
const DAYS := 360
const FIELDS := ["current_normal_used", "current_substitute_used", "deferred_normal_used", "deferred_substitute_used"]
const DEFERRED := ["old", "decay", "discard_open", "eligible", "requested", "cap", "repaid", "accrued",
    "closing", "discard_close", "lost_current"]


func _initialize() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 5)
    var scenario := args[0]
    var resume_test := args[1] == "restore"
    assert(scenario in ["supplied", "skew", "no-substitution", "recovery", "priced"])
    var schedule: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[2]))
    var master := Master.new()
    assert(master.load_profile().ok)
    var system := Household.new()
    var config := system.configure(master, args[4], START)
    assert(config.ok, str(config))
    var output := FileAccess.open(args[3], FileAccess.WRITE)
    assert(output != null)
    write(output, {"scenario": scenario, "restore": resume_test, "nominal": system.get_nominal_projection()})
    var stock := {}
    var started := Time.get_ticks_usec()
    for offset in range(DAYS):
        if resume_test and offset == 45:
            var json := JSON.stringify(system.snapshot(), "", true, true)
            system = Household.new()
            var restored := system.restore(master, args[4], JSON.parse_string(json))
            assert(restored.ok, str(restored))
        var supply := "skew"
        if scenario == "supplied":
            supply = "enough"
        elif scenario in ["recovery", "priced"] and offset >= 180:
            supply = "recovery"
        for city in schedule[supply]:
            if not stock.has(city):
                stock[city] = {}
            for pid in schedule[supply][city]:
                stock[city][pid] = stock[city].get(pid, 0.0) + schedule[supply][city][pid]
        var prices := {}
        if scenario == "priced" and offset >= 60 and offset < 90:
            prices = schedule.prices
        var result := system.step_day(START + offset, stock, prices)
        assert(result.ok, str(result))
        stock = result.closing_stock
        write(output, compact(result))
    write(output, {"state": system.snapshot(), "stock": stock, "elapsed_usec": Time.get_ticks_usec() - started})
    assert(output.get_error() == OK)
    print("360-day household complete: ", scenario, " ", args[1])
    quit()


func compact(result: Dictionary) -> Array:
    var flows := []
    for city in result.flows:
        for pid in result.flows[city]:
            var row: Dictionary = result.flows[city][pid]
            var entry: Array = [city, pid, row.opening, row.closing, row.correction]
            for field in FIELDS:
                entry.append(row[field])
            flows.append(entry)
    var classes := []
    for address in result.classes:
        for tier in ["low", "mid", "high"]:
            var row: Dictionary = result.classes[address][tier]
            var entry: Array = [address + ":" + tier, row.price.u0, row.price.u, row.price.index,
                row.current.normal, row.current.substituted, row.current.unmet]
            for field in DEFERRED:
                entry.append(row.deferred[field])
            entry.append(row.deferred.consumption.normal)
            entry.append(row.deferred.consumption.substituted)
            classes.append(entry)
    var lots := []
    for row in result.substitutions:
        lots.append([row.city_id, row.group_id, row["class"], row.phase, row.source, row.target, row.fulfillment, row.quantity])
    return [result.day, flows, classes, lots, result.desired_quantities, result.repayment_quantities]


func write(file: FileAccess, row: Variant) -> void:
    file.store_line(JSON.stringify(row, "", true, true))
