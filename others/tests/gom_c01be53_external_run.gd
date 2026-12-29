extends SceneTree

func _initialize() -> void:
    call_deferred("run")

func run() -> void:
    var args := OS.get_cmdline_user_args()
    var mode := args[0]
    var days := int(args[1])
    var tracking := args[2]
    var trial := int(args[3])
    var output := FileAccess.open(args[4], FileAccess.WRITE)
    var w = load("res://scenes/world.tscn").instantiate()
    w.external_trade_mode = mode
    w.finance_mode = args[5]
    w.npc_recirculation_mode = args[8]
    w.public_spending_mode = args[9]
    w.external_trade_profile = args[10]
    w.private_funds_per_rank = float(args[6])
    if args.size() > 12:
        w.data_dir = args[12].trim_suffix("/") + "/"
    if args.size() > 13:
        assert(args[13] in ["legacy", "demand_v1"])
        w.logistics_demand_mode = args[13]
    if args.size() > 14:
        w.logistics_demand_days = float(args[14])
    var orders: FileAccess
    if args.size() > 16:
        if w.has_method("get_order_state"):
            w.order_mode = args[16]
            orders = FileAccess.open(args[4] + ".orders", FileAccess.WRITE)
    root.add_child(w)
    await process_frame
    seed(trial)
    w.init_traders()
    w._weather_init_forecast()
    if tracking != "off":
        assert(w.start_economy_trace(tracking == "full"))
        w._trace.meta.seed = trial
        if args.size() > 15:
            w._trace.meta.sha = args[15]
    var begin := Time.get_ticks_msec()
    for i in range(days + 1):
        if args.size() > 11 and args[11] == "sea_outage":
            if i == 60 or i == 90:
                for route in w._external_trade.routes.values():
                    if route.transport == "sea":
                        assert(w.set_external_route_multiplier(route.id, 0.0 if i == 60 else 1.0))
        if args.size() > 11 and args[11] == "water_outage" and (i == 60 or i == 90):
            w.enable_water_logistics = i == 90
        var state: Dictionary = w._extract_save_state()
        if args.size() > 7 and args[7] == "full_state":
            state["private_finance"] = w.city_private
        if w.effective_npc_recirculation_mode() in ["basic", "extended"]:
            state["npc_last_stay_day"] = w._npc_last_stay_day
        if w.effective_public_spending_mode() != "off":
            state["public_last_spending_day"] = w._public_last_spending_day
        if args.size() > 16:
            var payload: Dictionary = w._make_save_payload()
            payload.meta.erase("saved_at")
            payload.meta.erase("game_version")
            payload.meta.erase("order_mode")
            payload.state.erase("order_book")
            state = payload
        output.store_line(JSON.stringify(state, "", true, true).sha256_text())
        if orders:
            orders.store_line(JSON.stringify(w.get_order_state(), "", true, true).sha256_text())
        if i < days:
            w.step_one_day()
    output.store_line("rng=%s" % randi())
    output.store_line("ms=%s" % (Time.get_ticks_msec() - begin))
    if tracking != "off":
        assert(w.stop_economy_trace())
        output.store_line(ProjectSettings.globalize_path(w._trace.path))
    quit()
