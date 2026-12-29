extends "res://others/tests/gom_c02c_d1_market_run.gd"


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 6 and OS.has_environment("XDG_DATA_HOME"))
    var settings := {"start_day": START, "reserve": "standard", "schedule": "phased_v1",
        "price_policy": "local_v1", "land_policy": args[0], "carrier_cost_policy": args[1], "land_seed": 40401}
    var count := int(args[2])
    var level := args[3]
    seed(40401)
    var world := make_world(settings)
    var output := FileAccess.open(args[5], FileAccess.WRITE)
    assert(output != null)
    write(output, {"source_kind": "land_trial", "observation_schema": 2, "settings": settings, "level": level,
        "run_kind": args[4], "days": count, "initial": world.make_market_trial_checkpoint(),
        "nominal": world.get_market_trial_nominal(), "products": world.products, "cities": world.cities,
        "routes": world.routes, "ports": world.city_ports, "warehouses": world._warehouse.definitions,
        "price_parameters": world.get_market_trial_price_parameters(),
        "execution": {"forecast": "nominal", "order_quantity": "floor", "finance": world.finance_mode,
            "order": world.order_mode, "warehouse": world.warehouse_mode, "relay": world.relay_mode,
            "search": world.carrier_search_mode, "wait": world.carrier_efficiency_mode,
            "reward_fixed_G": world.logistics_reward_base, "reward_G_per_capacity_day": world.logistics_reward_per_cap_day,
            "travel_G_per_day": world.travel_cost_per_day, "travel_tax_G_per_capacity": world.travel_tax_per_cap,
            "travel_rank_multiplier": world.rank_travel_multipliers, "trade_tax_rate": world.trade_tax_rate,
            "trade_tax_rank_k": world.rank_tax_k, "route_toll_on_depart": world.pay_toll_on_depart,
            "profit_same_day_departure": world.depart_same_day, "carrier_same_day_departure": world.logistics_depart_same_day,
            "empty_moves": world.logistics_allow_empty_move, "logistics_cross_province": world.logistics_unlock_cross_province},
        "units": {"money": "G", "qty": "product_unit", "cap": "capacity", "time": "day"}})
    var started := Time.get_ticks_usec()
    for offset in range(count):
        if offset == 45 and args[4] == "restore":
            var saved := world.make_market_trial_checkpoint_json()
            var restored := make_world(settings)
            var outcome := restored.restore_market_trial_checkpoint_json(saved)
            assert(outcome.ok, str(outcome))
            assert(saved == restored.make_market_trial_checkpoint_json())
            world.free()
            world = restored
        var stepped := world.step_land_trial_day(START + offset + 1, level)
        assert(stepped.ok, "Day %d %s" % [START + offset + 1, stepped])
        var checkpoint := world.make_market_trial_checkpoint()
        stepped["digest"] = JSON.stringify(checkpoint, "", true, true).sha256_text()
        stepped["core_digest"] = JSON.stringify(checkpoint.core, "", true, true).sha256_text()
        if level != "off":
            stepped.core.household = compact_household(stepped.core.household)
            stepped["search"] = checkpoint.search
            stepped["waits"] = checkpoint.waits
        write(output, stepped)
    write(output, {"final": world.make_market_trial_checkpoint(), "rng": randi(), "elapsed_usec": Time.get_ticks_usec() - started})
    assert(output.get_error() == OK)
    print("D-2b land complete ", settings.land_policy, " ", count, " ", level, " ", args[4])
    world.free()
    quit()
