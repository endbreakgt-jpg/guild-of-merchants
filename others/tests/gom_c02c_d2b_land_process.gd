extends "res://others/tests/gom_c02c_d1_market_run.gd"

const SETTINGS := {"start_day": START, "price_policy": "local_v1", "land_policy": "mixed_relay_v1"}


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 2 and args[0] in ["write", "resume"])
    seed(40401)
    var world := make_world(SETTINGS)
    if args[0] == "write":
        while world.day < 239:
            assert(world.step_land_trial_day(world.day + 1, "off").ok)
            if world._warehouse.book.entries.values().any(func(row): return row.kind == "relay"):
                break
        assert(world.day < 239)
        var output := FileAccess.open(args[1], FileAccess.WRITE)
        assert(output != null)
        output.store_string(world.make_market_trial_checkpoint_json())
        assert(output.get_error() == OK)
        output.close()
    else:
        var encoded := FileAccess.get_file_as_string(args[1])
        var restored := world.restore_market_trial_checkpoint_json(encoded)
        assert(restored.ok, str(restored))
        assert(world.make_market_trial_checkpoint_json() == encoded)
    assert(world._warehouse.book.entries.values().any(func(row): return row.kind == "relay"))
    for offset in range(7):
        var result := world.step_land_trial_day(world.day + 1, "off")
        assert(result.ok, str(result))
        print("checkpoint ", world.day, " ", world.make_market_trial_checkpoint_json().sha256_text())
    print("next RNG ", randi())
    world.free()
    quit()
