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
    var observe := args[7] == "observe"
    assert(mode in ["off", "observe_v1", "purchase_v1", "dual_v1", "mixed_v1"] and days > 0)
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
    root.add_child(world)
    world.relay_mode = "relay_v2"
    assert(world.relay_mode == "relay_v2")
    await process_frame
    assert(world.day == 120 and world.order_mode == mode and world.demand_mode == "B")
    var run_seed := args[8].to_int() if args.size() > 8 else 40401
    seed(run_seed)
    world.init_traders()
    world._weather_init_forecast()
    if trace_mode != "off":
        assert(world.start_economy_trace(trace_mode == "full"))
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
    for offset in range(days + 1):
        if observe and offset % 30 == 0:
            opportunities(world,obs_file)
        assert(world.day == 120 + offset)
        var payload: Dictionary = world._make_save_payload()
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
        "days":days, "end_day":world.day, "rng":next_rng, "rows":rows, "trace":trace_path,
        "order_mode":mode, "tracking":trace_mode, "finance_mode":world.finance_mode,
        "logistics_demand_mode":world.logistics_demand_mode,
        "step_usec":step_usec,"opening":opening,"ending":ending,"warehouse":warehouse,
        "rank_funds":world.private_funds_per_rank, "observed":observe, "elapsed_usec":Time.get_ticks_usec()-started}, "", true, true))
    out.close()
    world.free()
    quit()

const Warehouse = preload("res://scripts/warehouse_system.gd")

# Independent counterfactual for one product per dispatch. Observe every
# registered, unlocked adjacent lane; stock and cash are read only.
func opportunities(w, file: FileAccess) -> void:
    var cash: float = w.player.cash
    var free: int = w.player.cap - w._cargo_used(w.player)
    for source in w.adj:
        if not w.is_city_unlocked(source):
            continue
        for destination in w.adj[source]:
            if not w.is_city_unlocked(destination):
                continue
            var pilton: bool = w.cities[source].province == "Pilton" and w.cities[destination].province == "Pilton"
            var scope := "pilton" if pilton else "other"
            for pid in w.stock[source]:
                if not w.stock[destination].has(pid):
                    continue
                var stock: float = w.stock[source][pid].qty
                var size := maxi(1,int(w.products[pid].size))
                var ask: float = w.get_ask_price(source,pid)
                var bid: float = w.get_bid_price(destination,pid)
                var tax: float = w.get_trade_tax_rate(destination)
                var limit := mini(floori(stock),floori(float(free)/size))
                limit = mini(limit,floori(cash/ask))
                var chosen := []
                var best := -INF
                for quantity in range(1,limit+1):
                    var edge: Dictionary = w._calc_edge_travel_cost(source,destination,quantity*size)
                    if quantity*ask+edge.total > cash:
                        continue
                    var arriving := quantity
                    if w.enable_player_decay and w._is_perishable(pid):
                        var rule: Dictionary = w.product_decay_cfg.get(pid,{})
                        for age in range(1,int(edge.days)+1):
                            arriving = Warehouse.fresh_quantity(arriving,age,rule.get("rate",w.player_decay_default_rate),
                                rule.get("grace",w.player_decay_grace_default))
                    if arriving*bid > w.city_private[destination]:
                        continue
                    var profit: float = arriving*bid*(1.0-tax)-quantity*ask-edge.total
                    if profit > best:
                        best = profit
                        chosen = [w.day,source,destination,pid,scope,edge.days,quantity,arriving,stock,
                            ask,bid,tax,edge.total,profit,profit/edge.days]
                if not chosen.is_empty():
                    file.store_csv_line(PackedStringArray(chosen))

func digest(value: Variant) -> String:
    return JSON.stringify(value, "", true, true).sha256_text()
