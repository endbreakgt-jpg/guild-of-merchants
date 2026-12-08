extends "res://others/tests/gom_c02c_d1_market_run.gd"

const OBSERVATION_SCHEMA := 1


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 4 and OS.has_environment("XDG_DATA_HOME"))
    assert(args[0] in ["local_v1", "local_sensitive_v1"] and args[1] in ["full", "off"])
    assert(args[2] in ["continuous", "restore"])
    var settings := {"start_day": START, "reserve": "standard", "schedule": "phased_v1", "price_policy": args[0]}
    var detail: bool = args[1] == "full"
    seed(40401)
    var world := make_world(settings)
    var initial := world.make_market_trial_checkpoint()
    var output := FileAccess.open(args[3], FileAccess.WRITE)
    assert(output != null)
    write(output, {"observation_schema": OBSERVATION_SCHEMA, "profile": "economy_v1", "seed": 40401, "start_day": START,
        "price_policy": args[0], "price_parameters": world.get_market_trial_price_parameters(), "initial": initial,
        "nominal": world.get_market_trial_nominal(), "detail": detail, "restore": args[2] == "restore", "products": world.products,
        "cities": world.cities, "routes": world.routes, "ports": world.city_ports, "warehouses": world._warehouse.definitions})
    var started := Time.get_ticks_usec()
    for offset in range(DAYS):
        if args[2] == "restore" and offset == 45:
            var before := world.make_market_trial_checkpoint_json()
            var restored := make_world(settings)
            var result := restored.restore_market_trial_checkpoint_json(before)
            assert(result.ok, str(result))
            assert(restored.make_market_trial_checkpoint_json() == before)
            world.free()
            world = restored
        var next_day := START + offset + 1
        var row: Dictionary = world.step_market_trial_day(next_day, {}, detail)
        assert(row.ok, "Day %d: %s" % [next_day, row])
        var snapshot := world.make_market_trial_checkpoint()
        var receipt := {"day": next_day, "phase": "after_core_commit",
            "digest": JSON.stringify(snapshot, "", true, true).sha256_text(), "funds": snapshot.funds.values()}
        for key in FUNDS_FIELDS:
            assert(snapshot.funds[key] == initial.funds[key])
        if detail:
            receipt.merge({"prices": row.prices, "flows": row.flows, "industry": row.industry, "service": row.service,
                "household": compact_household(row.household), "max_residual": row.max_residual})
        write(output, receipt)
    write(output, {"final": world.make_market_trial_checkpoint(), "rng": randi(),
        "elapsed_usec": Time.get_ticks_usec() - started})
    assert(output.get_error() == OK)
    world.free()
    print("D-2a price trial complete: ", args[0], " ", args[1], " ", args[2])
    quit()
