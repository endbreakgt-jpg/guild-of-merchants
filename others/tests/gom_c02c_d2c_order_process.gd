extends "res://others/tests/gom_c02c_d1_market_run.gd"

const PROFILE := {"start_day": 119, "price_policy": "local_v1", "land_policy": "mixed_relay_v1",
    "order_quantity_policy": "reorder_lot_v1"}


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 2 and args[0] in ["write", "resume"])
    seed(40401)
    var world := make_world(PROFILE)
    if args[0] == "write":
        for day in range(120, 129):
            assert(world.step_land_trial_day(day, "off").ok)
        var output := FileAccess.open(args[1], FileAccess.WRITE)
        assert(output != null)
        output.store_string(world.make_market_trial_checkpoint_json())
        output.close()
    else:
        var saved := FileAccess.get_file_as_string(args[1])
        var result := world.restore_market_trial_checkpoint_json(saved)
        assert(result.ok and world.make_market_trial_checkpoint_json() == saved, str(result))
    for day in range(129, 136):
        assert(world.step_land_trial_day(day, "off").ok)
        print("checkpoint ", day, " ", world.make_market_trial_checkpoint_json().sha256_text())
    print("next RNG ", randi())
    world.free()
    quit()
