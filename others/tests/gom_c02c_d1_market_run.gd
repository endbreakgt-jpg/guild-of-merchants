extends SceneTree

const WorldScript = preload("res://scripts/world.gd")
const START := 119
const DAYS := 360
const FUNDS_FIELDS := ["private", "public", "treasury", "player"]
const DEFERRED := ["old", "decay", "discard_open", "eligible", "requested", "cap", "repaid", "accrued",
    "closing", "discard_close", "lost_current"]


func _initialize() -> void:
    call_deferred("run")


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 5 and OS.has_environment("XDG_DATA_HOME"))
    assert(args[2] in ["full", "off"] and args[3] in ["continuous", "restore"])
    var settings := {"start_day": START, "reserve": args[0], "schedule": args[1]}
    var detail: bool = args[2] == "full"
    seed(40401)
    var world := make_world(settings)
    var initial: Dictionary = world.make_market_trial_checkpoint()
    var output := FileAccess.open(args[4], FileAccess.WRITE)
    assert(output != null)
    write(output, {"initial": initial, "nominal": world.get_market_trial_nominal(), "detail": detail, "restore": args[3] == "restore",
        "products": world.products, "cities": world.cities, "routes": world.routes, "ports": world.city_ports,
        "warehouses": world._warehouse.definitions})
    var started := Time.get_ticks_usec()
    for offset in range(DAYS):
        if args[3] == "restore" and offset == 45:
            var checkpoint: Dictionary = world.make_market_trial_checkpoint()
            assert(not checkpoint.household.deferred.is_empty())
            assert(checkpoint.production.maintenance.values().any(func(row): return row.cycle_started))
            var restored := make_world(settings)
            var restored_result := restored.restore_market_trial_checkpoint_json(world.make_market_trial_checkpoint_json())
            assert(restored_result.ok, str(restored_result))
            assert(restored.make_market_trial_checkpoint() == checkpoint)
            world.free()
            world = restored
        var next_day := START + offset + 1
        var row: Dictionary = world.step_market_trial_day(next_day, {}, detail)
        assert(row.ok, "Day %d: %s" % [next_day, row])
        var snapshot: Dictionary = world.make_market_trial_checkpoint()
        var payload := JSON.stringify(snapshot, "", true, true)
        var receipt := {"day": next_day, "digest": payload.sha256_text(), "funds": snapshot.funds.values()}
        for key in FUNDS_FIELDS:
            assert(snapshot.funds[key] == initial.funds[key])
        if detail:
            receipt["flows"] = row.flows
            receipt["industry"] = row.industry
            receipt["service"] = row.service
            receipt["household"] = compact_household(row.household)
            receipt["max_residual"] = row.max_residual
        write(output, receipt)
    write(output, {"final": world.make_market_trial_checkpoint(), "rng": randi(),
        "elapsed_usec": Time.get_ticks_usec() - started})
    assert(output.get_error() == OK)
    world.free()
    print("D-1 market trial complete: ", args[0], " ", args[1], " ", args[2], " ", args[3])
    quit()


func make_world(settings: Dictionary) -> WorldScript:
    var world := WorldScript.new()
    world.finance_mode = "finite"
    world.external_trade_mode = "off"
    var requested := world.select_economy_profile("economy_v1", settings)
    assert(requested.ok, str(requested))
    root.add_child(world)
    assert(world.economy_profile_status().ok, str(world.economy_profile_status()))
    return world


func compact_household(report: Dictionary) -> Dictionary:
    var classes := []
    for address in report.classes:
        for tier in ["low", "mid", "high"]:
            var row: Dictionary = report.classes[address][tier]
            var entry: Array = [address + ":" + tier, row.price.u0, row.price.u, row.price.index,
                row.current.normal, row.current.substituted, row.current.unmet]
            for field in DEFERRED:
                entry.append(row.deferred[field])
            entry.append(row.deferred.consumption.normal)
            entry.append(row.deferred.consumption.substituted)
            classes.append(entry)
    var lots := []
    for row in report.substitutions:
        lots.append([row.city_id, row.group_id, row["class"], row.phase, row.source, row.target, row.fulfillment, row.quantity])
    return {"classes": classes, "lots": lots, "desired": report.desired_quantities, "repayment": report.repayment_quantities}


func write(file: FileAccess, value: Dictionary) -> void:
    file.store_line(JSON.stringify(value, "", true, true))
