extends SceneTree

func _initialize() -> void:
    call_deferred("run")

func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() >= 4 and OS.has_environment("XDG_DATA_HOME"))
    var mode := args[0]
    var days := args[1].to_int()
    var trace_mode := args[2]
    var path := args[3]
    assert(mode in ["off", "observe_v1", "purchase_v1", "dual_v1", "mixed_v1"] and days > 0)
    assert(trace_mode in ["off", "full", "reduced"])
    var world = load("res://scenes/world.tscn").instantiate()
    world.order_mode = mode
    var scenario := args[7] if args.size() > 7 else "off"
    if scenario != "off":
        world.warehouse_mode = "basic_v1"
    world.finance_mode = args[4] if args.size() > 4 else "finite"
    world.logistics_demand_mode = args[5] if args.size() > 5 else "demand_v1"
    world.logistics_demand_days = 5.0
    world.private_funds_per_rank = 1000
    world.external_trade_mode = "external"
    world.external_trade_profile = "balanced_v1"
    world.npc_recirculation_mode = "extended"
    world.public_spending_mode = "extended"
    root.add_child(world)
    if scenario in ["relay_v1", "relay_v2", "relay_control"]:
        var relay_mode := args[9] if args.size() > 9 else ("relay_v2" if scenario == "relay_control" else scenario)
        world.relay_mode = relay_mode
        assert(world.relay_mode == relay_mode)
    await process_frame
    assert(world.day == 120 and world.order_mode == mode and world.demand_mode == "B")
    var run_seed := args[8].to_int() if args.size() > 8 else 40401
    seed(run_seed)
    world.init_traders()
    world._weather_init_forecast()
    if scenario == "used":
        world.player.city = "RE0003"
        world.enable_player_decay = true
        # Keep a real roster member available at the dispatch city for explicit
        # handoff. The dispatched goods themselves come from the normal market.
        var stand_in: Dictionary = world.traders.back()
        stand_in.city = "RE0001"
        stand_in.role = "logistics"
        stand_in.province_lock = false
        stand_in.cap = 0
    if scenario == "relay_control":
        relay_setup(world)
    if trace_mode != "off":
        assert(world.start_economy_trace(trace_mode == "full"))
        world._trace.meta.seed = run_seed
        world._trace.meta.sha = args[6] if args.size() > 6 else "working-tree"
    if scenario == "relay_control":
        relay_start(world)
    var started := Time.get_ticks_usec()
    var step_usec := 0
    var rows: Array[Dictionary] = []
    var self_ids := []
    var relay_ids := []
    for offset in range(days + 1):
        if scenario == "used" and offset < days:
            exercise(world,offset,self_ids,relay_ids)
        assert(world.day == 120 + offset)
        var payload: Dictionary = world._make_save_payload()
        payload.meta.erase("game_version")
        payload.meta.erase("saved_at")
        payload.meta.erase("master_revision")
        payload.meta.erase("warehouse_mode")
        if scenario not in ["used", "relay_v1", "relay_v2", "relay_control"]:
            payload.state.erase("warehouse_book")
        payload.meta.erase("order_mode")
        var book: Dictionary = payload.state.order_book
        payload.state.erase("order_book")
        rows.append({"day":world.day, "state":digest(payload), "orders":digest(book)})
        if offset < days:
            var step_start := Time.get_ticks_usec()
            world.step_one_day()
            step_usec += Time.get_ticks_usec() - step_start
    if scenario == "used":
        assert(not self_ids.is_empty() and not relay_ids.is_empty())
    var next_rng := randi()
    var trace_path := ""
    if trace_mode != "off":
        assert(world.stop_economy_trace())
        trace_path = ProjectSettings.globalize_path(world._trace.path)
    var out := FileAccess.open(path, FileAccess.WRITE)
    assert(out != null)
    out.store_string(JSON.stringify({"complete":true, "seed":run_seed, "start_day":120,
        "days":days, "end_day":world.day, "rng":next_rng, "rows":rows, "trace":trace_path,
        "order_mode":mode, "tracking":trace_mode, "finance_mode":world.finance_mode,
        "logistics_demand_mode":world.logistics_demand_mode,
        "step_usec":step_usec, "elapsed_usec":Time.get_ticks_usec()-started}, "", true, true))
    out.close()
    world.free()
    quit()

const Finance = preload("res://scripts/finance_system.gd")

func exercise(world, offset: int, self_ids: Array, relay_ids: Array) -> void:
    var owner := Finance.actor(world.player,true)
    var city: String = world.player.city
    if offset == 0:
        assert(world.player_buy("PR024",4))
        var fish: int = world.warehouse_deposit(owner,city,"PR024",4,30)
        assert(fish > 0)
        self_ids.append(fish)
        assert(world.player_buy("PR002",3))
        var wool: int = world.warehouse_deposit(owner,city,"PR002",3,1)
        assert(wool > 0)
        self_ids.append(wool)
        assert(world._real_settle([Finance.leg(owner,Finance.private_account(city),world.player.cash,"fixture_loan")],[city,"",0,"loan"]))
    if offset == 4:
        var book: Dictionary = world.get_warehouse_state()
        assert(book.entries[str(self_ids[1])].unpaid > 0)
        assert(not world.warehouse_withdraw(owner,self_ids[1]))
        assert(world._real_settle([Finance.leg(Finance.private_account(city),owner,0.05,"fixture_loan_return")],[city,"",0,"loan"]))
    if offset == 7:
        assert(world._real_settle([Finance.leg(Finance.private_account(city),owner,50.0,"fixture_loan_return")],[city,"",0,"loan"]))
    if offset == 9:
        assert(world.warehouse_withdraw(owner,self_ids[1]))
    if offset == 1:
        for npc in world.traders:
            var movement: Dictionary = npc.get("carrier_job",{})
            if movement.get("movement_kind") != "mixed" or movement.departure_day != world.day:
                continue
            for job in movement.jobs.duplicate():
                var id: int = world.warehouse_park_commission(Finance.actor(npc),job.job_id,3)
                if id > 0:
                    relay_ids.append(id)
            if not relay_ids.is_empty():
                break
        assert(not relay_ids.is_empty())
    if offset == 3:
        var stand_in: Dictionary = world.traders.back()
        stand_in.cap = 30
        var entries: Dictionary = world.get_warehouse_state().entries
        var target: Dictionary = entries[str(relay_ids[0])]
        assert(target.depositor != Finance.actor(stand_in))
        assert(world.warehouse_handoff(target.payer,Finance.actor(stand_in),target.id))
    if offset >= 4 and offset < 24:
        var entries: Dictionary = world.get_warehouse_state().entries
        for id in relay_ids:
            var entry: Dictionary = entries.get(str(id),{})
            if entry.is_empty():
                continue
            for npc in world.traders:
                if world.warehouse_handoff(entry.payer,Finance.actor(npc),id):
                    break

func digest(value: Variant) -> String:
    return JSON.stringify(value, "", true, true).sha256_text()

func relay_setup(world) -> void:
    for city in ["RE0001", "RE0003", "RE0007"]:
        world._ensure_stock_record(city,"PR002")
    world.stock.RE0001.PR002.qty = 500.0
    world.stock.RE0007.PR002.qty = 0.0
    world.stock.RE0007.PR002.target = 100.0
    for i in [0,1,2]:
        var npc: Dictionary = world.traders[i]
        npc.role = "logistics"
        npc.province_lock = false
        npc.city = "RE0001" if i < 2 else "RE0003"

func relay_start(world) -> void:
    world._orders.evaluate(world)
    for i in [0,1]:
        var npc: Dictionary = world.traders[i]
        var offer: Dictionary = world.RelayTransport.quote(world,npc,"RE0003","RE0007","PR002",
            world._commission_incoming(),3+i,"purchase")
        assert(not offer.is_empty())
        assert(world._dispatch_commission(npc,{"source_city":"RE0001","hub":"RE0003",
            "destination_city":"RE0007","jobs":[offer]}))
