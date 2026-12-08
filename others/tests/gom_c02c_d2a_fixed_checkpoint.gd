extends "res://others/tests/gom_c02c_d1_market_run.gd"

func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 1 and OS.has_environment("XDG_DATA_HOME"))
    var world := make_world({"start_day": START, "reserve": "standard", "schedule": "phased_v1"})
    for date in range(START + 1, 165):
        var result := world.step_market_trial_day(date, {}, false)
        assert(result.ok, str(result))
    var output := FileAccess.open(args[0], FileAccess.WRITE)
    assert(output != null)
    output.store_string(world.make_market_trial_checkpoint_json())
    assert(output.get_error() == OK)
    output.close()
    world.free()
    quit()
