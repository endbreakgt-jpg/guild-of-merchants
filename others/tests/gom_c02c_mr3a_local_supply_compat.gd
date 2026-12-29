extends "res://others/tests/gom_c02c_d1_market_run.gd"


func run() -> void:
    assert(OS.has_environment("XDG_DATA_HOME"))
    for mode in ["", "off", "purpose_stock_v1", "purpose_orders_v1", "regional_price_v1"]:
        seed(40401)
        var opts := {"price_policy": "local_v1", "start_day": 119}
        if not mode.is_empty():
            opts["market_reconstruction_mode"] = mode
        var world := make_world(opts)
        var hashes := []
        for day in range(119, 122):
            if day > 119:
                var step := world.step_market_trial_day(day, {}, false)
                assert(step.ok, str(step))
            hashes.append(world.make_market_trial_checkpoint_json().sha256_text())
        print("compat ", mode, " ", world.make_market_trial_checkpoint().schema, " ", hashes, " ", randi())
        world.free()
    quit()
