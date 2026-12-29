extends "res://others/tests/gom_c01b3a_industry_demand_cases.gd"

func run() -> void:
    var args := OS.get_cmdline_user_args()
    var w = _world()
    w.npc_recirculation_mode = "extended"
    w.public_spending_mode = "extended"
    w.order_mode = args[0]
    seed(40401)
    w.init_traders()
    w._weather_init_forecast()
    if args[1] != "off":
        assert(w.start_economy_trace(args[1] == "full"))
    var begin := Time.get_ticks_msec()
    for i in range(120):
        w.step_one_day()
    print("days_ms=", Time.get_ticks_msec() - begin, " next_rng=", randi())
    if w._trace.active:
        assert(w.stop_economy_trace())
    w.free()
    quit()
