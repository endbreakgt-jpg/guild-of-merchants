extends "res://others/tests/gom_c02c_d1_market_run.gd"


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 7 and OS.has_environment("XDG_DATA_HOME"))
    var count := int(args[2])
    assert(count >= 1 and count <= 360 and args[3] in ["off", "summary", "core", "detail"])
    assert(args[4] in ["continuous", "restore"])
    assert(args[6].length() == 40 and args[6].is_valid_hex_number(false))
    var settings := {"start_day": START, "reserve": "standard", "schedule": "phased_v1",
        "price_policy": "local_v1", "land_policy": "mixed_relay_v1", "carrier_cost_policy": "paid_v1",
        "land_seed": 40401, "order_quantity_policy": args[0], "arrival_policy": args[1]}
    seed(40401)
    var world := make_world(settings)
    var output := FileAccess.open(args[5], FileAccess.WRITE)
    assert(output != null)
    var geography := JSON.stringify([world.cities, world.routes, world.city_ports, world._warehouse.definitions], "", true, true)
    write(output, {"source_kind": "land_trial", "observation_schema": 3, "source_sha": args[6],
        "geography_sha256": geography.sha256_text(), "settings": settings, "level": args[3],
        "run_kind": args[4], "days": count, "initial": world.make_market_trial_checkpoint(),
        "nominal": world.get_market_trial_nominal(), "products": world.products, "cities": world.cities,
        "routes": world.routes, "ports": world.city_ports, "warehouses": world._warehouse.definitions,
        "price_parameters": world.get_market_trial_price_parameters(),
        "execution": {"forecast": "nominal", "finance": world.finance_mode, "order_mode": world.order_mode,
            "warehouse_mode": world.warehouse_mode, "relay_mode": world.relay_mode, "search_mode": world.carrier_search_mode,
            "wait_mode": world.carrier_efficiency_mode, "reward_fixed_G": world.logistics_reward_base,
            "reward_per_capacity_day_G": world.logistics_reward_per_cap_day},
        "quotes": quotes(world), "units": {"money": "G", "qty": "product_unit", "cap": "capacity", "time": "day"}})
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
        var level := "core" if args[3] == "summary" else args[3]
        var stepped := world.step_land_trial_day(START + offset + 1, level)
        assert(stepped.ok, "Day %d %s" % [START + offset + 1, stepped])
        var checkpoint := world.make_market_trial_checkpoint()
        stepped["digest"] = JSON.stringify(checkpoint, "", true, true).sha256_text()
        stepped["core_digest"] = JSON.stringify(checkpoint.core, "", true, true).sha256_text()
        if level != "off":
            stepped["profit_actors"] = actor_observation(world)
            stepped["search"] = checkpoint.search
            stepped["waits"] = checkpoint.waits
            if args[3] == "summary":
                stepped = summarize(world, stepped)
            else:
                stepped.core.household = compact_household(stepped.core.household)
        write(output, stepped)
    write(output, {"final": world.make_market_trial_checkpoint(), "rng": randi(), "elapsed_usec": Time.get_ticks_usec() - started})
    assert(output.get_error() == OK)
    print("D-2c complete ", args)
    world.free()
    quit()


func quotes(w) -> Dictionary:
    var roads := {}
    for route in w.routes:
        for lane in [[route.from, route.to], [route.to, route.from]]:
            var empty: Dictionary = w._calc_edge_travel_cost(lane[0], lane[1], 0)
            var loaded: Dictionary = w._calc_edge_travel_cost(lane[0], lane[1], 30)
            roads[lane[0] + "/" + lane[1]] = {"days": empty.days, "travel_G": empty.travel, "toll_G": empty.toll,
                "rank_multiplier": empty.rank_mult, "tax_multiplier": empty.tax_mult, "cap30_G": loaded.total}
    var tax := {}
    for city in w.cities:
        tax[city] = w.get_trade_tax_rate(city)
    return {"roads": roads, "sale_tax": tax, "travel_per_day": w.travel_cost_per_day,
        "travel_tax_per_capacity": w.travel_tax_per_cap, "trade_tax": w.trade_tax_rate, "rank_tax_k": w.rank_tax_k,
        "rank_multipliers": w.rank_travel_multipliers, "toll_on_depart": w.pay_toll_on_depart}


func actor_observation(w) -> Array:
    var rows := []
    for actor in w.traders:
        if actor.role == "profit":
            rows.append({"id": actor.id, "city": actor.city, "dest": actor.get("dest"), "enroute": actor.enroute,
                "home_province": actor.home_province, "province_lock": actor.province_lock, "greedy": actor.greedy})
    return rows


func summarize(w, row: Dictionary) -> Dictionary:
    # Retain real quotes and final acceptance inputs for the non-intervention analysis.
    var counts := {"buy_pairs": 0, "sell_pairs": 0, "lots": 0, "equipment_under_one": 0,
        "job_depart": 0, "job_deliver": 0, "new_market": 0, "profit_depart": 0, "profit_sale": 0,
        "paid_G": 0.0, "capacity_days": 0, "empty_legs": 0}
    var group := {}
    var acceptance := {}
    var reasons := {}
    for city in row.forecast:
        acceptance[city] = {}
        for pid in row.market_final[city]:
            acceptance[city][pid] = row.forecast[city][pid].acceptance_target
        for item in row.forecast[city].values():
            counts.buy_pairs += int(item.get("buy_qty", item.buy_floor) > 0)
            counts.sell_pairs += int(item.sell_floor > 0)
            if item.has("comparison"):
                var decision: Dictionary = item.comparison.decision
                counts.lots += int(decision.reason == "durable_lot")
                reasons[decision.reason] = reasons.get(decision.reason, 0) + 1
    for item in row.core.industry.equipment.values():
        counts.equipment_under_one += int(item < 1.0 - 1e-9)
    for address in row.core.household.classes:
        var gid: String = address.get_slice(":", 1)
        for tier in ["low", "mid", "high"]:
            var item: Dictionary = row.core.household.classes[address][tier]
            var values: Dictionary = group.get_or_add(gid + ":" + tier, {"desired": 0.0, "unmet": 0.0})
            values.desired += item.price.u
            values.unmet += item.current.unmet
    for event in row.events:
        match event.type:
            "carrier_depart", "carrier_arrive":
                var movement: Dictionary = event.movement
                var jobs: Array = movement.get("jobs", [movement] if movement.movement_kind == "commission" else [])
                if event.type == "carrier_depart":
                    counts.paid_G += movement.get("recirculation_travel", {}).get("paid", 0.0)
                    counts.empty_legs += int(movement.movement_kind == "empty")
                    for job in jobs:
                        counts.capacity_days += job.quantity * w.products[job.product_id].size * movement.days
                        counts.job_depart += int(not job.get("relayed", false))
                elif movement.get("hub") != movement.destination_city:
                    counts.job_deliver += jobs.size()
            "market_register":
                counts.new_market += 1
            "profit_depart", "profit_sale":
                counts[event.type] += 1
    return {"ok": row.ok, "day": row.day, "phase": row.phase, "digest": row.digest, "core_digest": row.core_digest,
        "funds": row.funds, "market_final": row.market_final, "acceptance": acceptance, "arrivals": row.arrivals,
        "group": group, "counts": counts, "reasons": reasons, "rejects": row.rejects, "profit_actors": row.profit_actors}
