extends "res://others/tests/gom_c02c_d1_market_run.gd"

const SPLIT_DAY := 180
const LAST_DAY := 185


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 2 and args[0] in ["write", "resume"] and OS.has_environment("XDG_DATA_HOME"))
    seed(40401)
    var world := make_world({"start_day": START, "price_policy": "local_v1"})
    if args[0] == "write":
        for date in range(START + 1, SPLIT_DAY + 1):
            var result := world.step_market_trial_day(date, {}, false)
            assert(result.ok, str(result))
        var output := FileAccess.open(args[1], FileAccess.WRITE)
        assert(output != null)
        output.store_string(world.make_market_trial_checkpoint_json())
        assert(output.get_error() == OK)
        output.close()
    else:
        var source := FileAccess.get_file_as_string(args[1])
        assert(not source.is_empty() and world.restore_market_trial_checkpoint_json(source).ok)
        assert(world.day == SPLIT_DAY and world.make_market_trial_checkpoint_json() == source)
    for date in range(SPLIT_DAY + 1, LAST_DAY + 1):
        var result := world.step_market_trial_day(date, {}, false)
        assert(result.ok, str(result))
        print("checkpoint ", date, " ", world.make_market_trial_checkpoint_json().sha256_text())
    print("next RNG ", randi())
    world.free()
    quit()
