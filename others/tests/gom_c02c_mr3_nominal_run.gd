extends "res://others/tests/gom_c02c_d1_market_run.gd"


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 2 and args[1].length() == 40 and OS.has_environment("XDG_DATA_HOME"))
    seed(40401)
    var world := make_world({"start_day": START, "price_policy": "local_v1",
        "market_reconstruction_mode": "purpose_orders_v1"})
    var snapshot := world.make_market_trial_checkpoint()
    var costs := {"travel_per_day": world.travel_cost_per_day, "tax_per_capacity": world.travel_tax_per_cap,
        "pay_toll": world.pay_toll_on_depart, "sale_tax": world.trade_tax_rate, "rank_tax_k": world.rank_tax_k,
        "rank_multipliers": world.rank_travel_multipliers}
    var ranks := {}
    var legacy_ranks := {}
    for cid in world.cities:
        ranks[cid] = world.cities[cid].rank
        legacy_ranks[cid] = world.cities[cid].legacy_rank
    var output := FileAccess.open(args[0], FileAccess.WRITE)
    assert(output != null)
    write(output, {"source": args[1], "engine": Engine.get_version_info().string,
        "settings": world._market_trial_options, "day": world.day, "master": snapshot.fingerprint,
        "nominal": world.get_market_trial_nominal(), "products": world.products,
        "routes": world.routes, "ranks": ranks, "legacy_ranks": legacy_ranks, "costs": costs, "next_rng": randi()})
    assert(output.get_error() == OK)
    output.close()
    world.free()
    print("MR-3 nominal export complete")
    quit()
