extends "res://others/tests/gom_c02a_economy_diagnosis_run.gd"

const RUN_SEED := 40401
const DAYS := 120
const START := 120
const SLOT := 56


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 7 and OS.has_environment("XDG_DATA_HOME"))
    var scenario := args[0]
    var trace_mode := args[1]
    var observation := args[2]
    var save_action := args[3]
    var path := args[4]
    var baseline_sha := args[5]
    var broken_profile := args[6]
    assert(scenario in ["default", "finite"] and trace_mode in ["off", "reduced", "full"])
    assert(observation in ["off", "observe"] and save_action in ["none", "write", "resume"])
    assert(save_action != "resume" or trace_mode == "off")

    var world = load("res://scenes/world.tscn").instantiate()
    if scenario == "finite":
        world.order_mode = "mixed_v1"
        world.warehouse_mode = "basic_v1"
        world.finance_mode = "finite"
        world.logistics_demand_mode = "demand_v1"
        world.logistics_demand_days = 5.0
        world.private_funds_per_rank = 1000
        world.external_trade_mode = "external"
        world.external_trade_profile = "balanced_v1"
        world.npc_recirculation_mode = "extended"
        world.public_spending_mode = "extended"
    root.add_child(world)
    if scenario == "finite":
        world.relay_mode = "relay_v2"
        world.carrier_search_mode = "overlap_v1"
        world.carrier_efficiency_mode = "wait_v1"
        assert(world.relay_mode == "relay_v2" and world.carrier_search_mode == "overlap_v1" and world.carrier_efficiency_mode == "wait_v1")
    await process_frame
    assert(world.day == START and world.demand_mode == "B")
    assert(world.logistics_reward_base == 3.0 and world.logistics_reward_per_cap_day == 0.25
        and world.travel_cost_per_day == 2.0 and world.travel_tax_per_cap == 0.05 and world.npc_stay_cost == 1.0)

    # Same initialisation/seed order as the PR #37 runner.
    seed(RUN_SEED)
    world.init_traders()
    world._weather_init_forecast()
    if trace_mode != "off":
        assert(world.start_economy_trace(trace_mode == "full"))
        world._trace.meta.seed = RUN_SEED
        world._trace.meta.sha = baseline_sha
    var opening := actor_balances(world, false)
    var settings: Dictionary = world._make_save_payload().meta.duplicate(true)
    settings.erase("saved_at")
    var master: RefCounted
    var catalog_hash := ""
    if observation == "observe":
        # Dynamic load lets this runner run unchanged on baseline, where the script is absent.
        master = load("res://scripts/economy_master.gd").new()
    var rows: Array[Dictionary] = []
    var started := Time.get_ticks_usec()
    var step_usec := 0
    for offset in range(DAYS + 1):
        assert(world.day == START + offset)
        if master != null and offset in [0, 30, 60]:
            var before := state_hash(world)
            var result: Dictionary = master.load_profile()
            assert(result.ok, str(result.errors))
            catalog_hash = digest(master.snapshot())
            assert(not master.load_profile(broken_profile).ok and digest(master.snapshot()) == catalog_hash)
            exercise_observer(master, world.day)
            assert(state_hash(world) == before and world.products.size() == 36)
            assert(world.products.PR001.base == 12 and world.products.PR001.size == 2)
            assert(not world.products.has("PR081"))
        if offset == 60:
            if save_action == "write":
                assert(world.save_to_slot(SLOT), world.save_message)
                assert(DirAccess.copy_absolute(world._slot_path(SLOT), path + ".save") == OK)
            elif save_action == "resume":
                resume(world, path + ".save", master, catalog_hash)
        var payload: Dictionary = world._make_save_payload()
        rows.append({
            "day": world.day,
            "state": state_hash(world),
            "orders": digest(payload.state.order_book),
            "warehouse": digest(payload.state.warehouse_book),
            "cargo": digest(payload.state.npc),
            "search": digest(world._carrier_search.snapshot()),
            "waits": digest(world._carrier_efficiency.waits),
        })
        if offset < DAYS:
            var step_start := Time.get_ticks_usec()
            world.step_one_day()
            step_usec += Time.get_ticks_usec() - step_start

    var next_rng := randi()
    var trace_path := ""
    if trace_mode != "off":
        assert(world.stop_economy_trace())
        trace_path = ProjectSettings.globalize_path(world._trace.path)
    var out := FileAccess.open(path, FileAccess.WRITE)
    assert(out != null)
    out.store_string(JSON.stringify({
        "complete": true, "seed": RUN_SEED, "start_day": START, "days": DAYS, "end_day": world.day,
        "rows": rows, "rng": next_rng, "trace": trace_path, "tracking": trace_mode, "observation": observation,
        "opening": opening, "ending": actor_balances(world, true), "warehouse": world.get_warehouse_state(),
        "finance_mode": world.finance_mode, "order_mode": world.order_mode,
        "logistics_demand_mode": world.logistics_demand_mode, "rank_funds": world.private_funds_per_rank,
        "carrier_search_mode": world.carrier_search_mode, "carrier_efficiency_mode": world.carrier_efficiency_mode,
        "trial": "S0", "trial_values": {"base": 3.0, "cap_day": 0.25, "travel_day": 2.0, "travel_tax": 0.05, "stay": 1.0},
        "settings": settings, "catalog_hash": catalog_hash, "save_action": save_action,
        "step_usec": step_usec, "elapsed_usec": Time.get_ticks_usec() - started,
    }, "", true, true))
    out.close()
    print("Regression complete: ", scenario, " ", observation, " ", trace_mode, " ", save_action)
    world.free()
    quit()


func actor_balances(world, at_end: bool) -> Dictionary:
    var record := {"cities": world.city_private.duplicate(), "player": world.player.cash, "npcs": {}}
    for npc in world.traders:
        var actor := {"cash": npc.cash, "city": npc.city, "home_province": npc.home_province, "role": npc.role}
        if at_end:
            actor["cargo"] = npc.cargo.duplicate()
        record.npcs[npc.id] = actor
    return record


func state_hash(world) -> String:
    var payload: Dictionary = world._make_save_payload()
    payload.meta.erase("game_version")
    payload.meta.erase("saved_at")
    return digest(payload)


func resume(world, source: String, master: RefCounted, catalog_hash: String) -> void:
    var before := state_hash(world)
    var path: String = world._slot_path(SLOT)
    assert(DirAccess.make_dir_recursive_absolute(path.get_base_dir()) == OK)
    assert(DirAccess.copy_absolute(source, path) == OK)
    assert(world.get_slot_summary(SLOT).status == "valid")
    var old: Dictionary = world._save.read(path)
    assert(old.meta.ver == 3 and old.meta.master_revision == 5)
    assert(world.load_from_slot(SLOT), world.save_message)
    assert(state_hash(world) == before, "State differs after loading the Day180 baseline save")
    assert(world.save_to_slot(SLOT), world.save_message)
    var saved: Dictionary = world._save.read(path)
    for document in [old, saved]:
        document.meta.erase("game_version")
        document.meta.erase("saved_at")
    assert(digest(old) == digest(saved), "Resaved payload differs")
    assert(world.load_from_slot(SLOT) and state_hash(world) == before, world.save_message)

    var broken := FileAccess.open(world._slot_path(SLOT + 1), FileAccess.WRITE)
    broken.store_string("{ invalid save")
    broken.close()
    assert(not world.load_from_slot(SLOT + 1) and state_hash(world) == before)
    if master != null:
        assert(digest(master.snapshot()) == catalog_hash)


func exercise_observer(_master: RefCounted, _day: int) -> void:
    pass
