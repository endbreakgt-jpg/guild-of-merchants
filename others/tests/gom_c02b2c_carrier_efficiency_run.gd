extends "res://others/tests/gom_c02a_economy_diagnosis_run.gd"

func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 13 and OS.has_environment("XDG_DATA_HOME"))
    var mode := args[0]
    var days := args[1].to_int()
    var trace_mode := args[2]
    var path := args[3]
    var observe := args[7] == "observe"
    assert(mode == "mixed_v1" and days > 0 and args[7] in ["plain", "observe"])
    assert(trace_mode in ["off", "full", "reduced"])
    var world = load("res://scenes/world.tscn").instantiate()
    world.order_mode = mode
    world.warehouse_mode = "basic_v1"
    world.finance_mode = args[4] if args.size() > 4 else "finite"
    world.logistics_demand_mode = args[5] if args.size() > 5 else "demand_v1"
    world.logistics_demand_days = 5.0
    world.private_funds_per_rank = args[9].to_int()
    world.external_trade_mode = "external"
    world.external_trade_profile = "balanced_v1"
    world.npc_recirculation_mode = "extended"
    world.public_spending_mode = "extended"
    var trial := args[10]
    assert(trial in ["S0","A","B","C","D","E"])
    assert(world.logistics_reward_base == 3.0 and world.logistics_reward_per_cap_day == 0.25
        and world.travel_cost_per_day == 2.0 and world.travel_tax_per_cap == 0.05 and world.npc_stay_cost == 1.0)
    match trial:
        "A": world.logistics_reward_base = 4.0
        "B": world.logistics_reward_base = 5.0
        "C": world.logistics_reward_per_cap_day = 0.35
        "D": world.logistics_reward_per_cap_day = 0.50
        "E": world.travel_cost_per_day = 1.5
    var values := {"base":world.logistics_reward_base,"cap_day":world.logistics_reward_per_cap_day,
        "travel_day":world.travel_cost_per_day,"travel_tax":world.travel_tax_per_cap,"stay":world.npc_stay_cost}
    root.add_child(world)
    world.relay_mode = "relay_v2"
    assert(world.relay_mode == "relay_v2")
    world.carrier_search_mode = args[11]
    assert(world.carrier_search_mode == args[11])
    world.carrier_efficiency_mode = args[12]
    assert(world.carrier_efficiency_mode == args[12])
    await process_frame
    assert(world.day == 120 and world.order_mode == mode and world.demand_mode == "B")
    var run_seed := args[8].to_int()
    seed(run_seed)
    world.init_traders()
    world._weather_init_forecast()
    if trace_mode != "off":
        assert(world.start_economy_trace(trace_mode == "full"))
        world._trace.meta.trial = trial
        world._trace.meta.trial_values = values
        world._trace.meta.seed = run_seed
        world._trace.meta.sha = args[6] if args.size() > 6 else "working-tree"
    var opening := {"cities":world.city_private.duplicate(),"player":world.player.cash,"npcs":{}}
    for npc in world.traders:
        opening.npcs[npc.id] = {"cash":npc.cash,"city":npc.city,"home_province":npc.home_province,"role":npc.role}
    var obs_file: FileAccess
    if observe:
        obs_file = FileAccess.open(path + ".opportunities.csv",FileAccess.WRITE)
        assert(obs_file != null)
        obs_file.store_line("day,source,destination,product,scope,days,qty,arriving_qty,source_stock,ask,bid,tax_rate,travel,profit,profit_day")
    var started := Time.get_ticks_usec()
    var step_usec := 0
    var rows: Array[Dictionary] = []
    var state_file := FileAccess.open(path + ".search.jsonl",FileAccess.WRITE)
    assert(state_file != null)
    for offset in range(days + 1):
        if observe and offset % 30 == 0:
            opportunities(world,obs_file)
        assert(world.day == 120 + offset)
        var payload: Dictionary = world._make_save_payload()
        state_file.store_line(JSON.stringify({"day":world.day,
            "state":world._carrier_search.snapshot(),"efficiency":world._carrier_efficiency.waits,"actors":world.traders.map(func(t): return {
                "id":t.id,"city":t.city,"cash":t.cash,"enroute":t.enroute,
                "job_kind":t.get("carrier_job",{}).get("movement_kind",""),"destination":t.dest})}, "", true, true))
        payload.meta.erase("game_version")
        payload.meta.erase("saved_at")
        payload.meta.erase("master_revision")
        payload.meta.erase("warehouse_mode")
        payload.meta.erase("order_mode")
        var book: Dictionary = payload.state.order_book
        payload.state.erase("order_book")
        rows.append({"day":world.day, "state":digest(payload), "orders":digest(book)})
        if offset < days:
            var step_start := Time.get_ticks_usec()
            world.step_one_day()
            step_usec += Time.get_ticks_usec() - step_start
    state_file.close()
    if observe:
        obs_file.close()
    var ending := {"cities":world.city_private.duplicate(),"player":world.player.cash,"npcs":{}}
    for npc in world.traders:
        ending.npcs[npc.id] = {"cargo":npc.cargo.duplicate(),"cash":npc.cash,"city":npc.city,"role":npc.role}
    var warehouse: Dictionary = world.get_warehouse_state()
    var next_rng := randi()
    var trace_path := ""
    if trace_mode != "off":
        assert(world.stop_economy_trace())
        trace_path = ProjectSettings.globalize_path(world._trace.path)
    var out := FileAccess.open(path, FileAccess.WRITE)
    assert(out != null)
    out.store_string(JSON.stringify({"complete":true, "seed":run_seed, "start_day":120,
        "trial":trial,"trial_values":values,"days":days, "end_day":world.day, "rng":next_rng, "rows":rows, "trace":trace_path,
        "order_mode":mode, "tracking":trace_mode, "finance_mode":world.finance_mode,
        "logistics_demand_mode":world.logistics_demand_mode,
        "step_usec":step_usec,"opening":opening,"ending":ending,"warehouse":warehouse,
        "rank_funds":world.private_funds_per_rank, "observed":observe,"carrier_search_mode":world.carrier_search_mode,"carrier_efficiency_mode":world.carrier_efficiency_mode, "elapsed_usec":Time.get_ticks_usec()-started}, "", true, true))
    out.close()
    world.free()
    quit()
