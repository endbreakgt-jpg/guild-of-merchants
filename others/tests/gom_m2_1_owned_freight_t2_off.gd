extends "res://others/tests/gom_c02c_mr5b2e1a2_carrier_position_run.gd"

# M2-1 dedicated T2 OFF-mode test entry.
# Inheritance chain:
#   gom_c02c_mr5a_profit_npc_run.gd
#   -> gom_c02c_mr5b1_carrier_run.gd
#   -> gom_c02c_mr5b2a_relay_foundation_run.gd
#   -> gom_c02c_mr5b2d_logistics_evaluation_run.gd  (hardcodes m.advance(true, "", audit))
#   -> gom_c02c_mr5b2e1_staple_diagnosis_run.gd
#   -> gom_c02c_mr5b2e1a2_carrier_position_run.gd
#   -> gom_m2_1_owned_freight_t2_off.gd (overrides play() to call m.advance(false, "", false))
#
# Does NOT modify any existing runner, core script, or economy condition.


func play():
    var args := OS.get_cmdline_user_args()
    if args.size() < 2:
        push_error("usage: <out_jsonl> <count> [flags...]")
        quit(2)
        return
    var out_path := String(args[0])
    var count := int(args[1])
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    if m == null or w == null or not m.ready() or m.relay == null or m.background == null:
        push_error("t2_off failed to initialize market: " + String(scene.startup_error))
        scene.free()
        quit(1)
        return
    var bg_coeff: String = m.background.coefficient()
    if bg_coeff != "0.025":
        push_error("t2_off expects legacy background 0.025, got " + bg_coeff)
        scene.free()
        quit(1)
        return

    if not args.has("--quiet-position"):
        push_error("t2_off requires --quiet-position so carrier_position_run.frame() keeps position_observe=false")
        scene.free()
        quit(2)
        return

    # Force detail OFF, audit OFF, and position observation OFF explicitly.
    m.position_observe = false
    var bg_measured_state := "na_legacy_0.025"
    if "measured" in m.background:
        m.background.measured = false
        bg_measured_state = "false"

    out = FileAccess.open(out_path, FileAccess.WRITE)
    if out == null:
        push_error("t2_off cannot open output: " + out_path)
        scene.free()
        quit(1)
        return

    var init_frame: Dictionary = frame()
    if m.position_observe:
        push_error("t2_off position_observe turned on during initial frame()")
        out.close()
        scene.free()
        quit(1)
        return

    var header := {
        "initial": init_frame,
        "master": m.core._metadata,
        "areas": m.areas,
        "settings": w._market_trial_options,
        "geo": JSON.stringify([w.cities, w.routes, w.city_ports, w._warehouse.definitions], "", true, true).sha256_text(),
        "schema": 1,
        "homes": m.Carrier.HOMES,
        "profit": m.profit_mode,
        "auto": m.auto_enabled,
        "scale": bg_coeff,
        "seed": 40401,
        "metrics_mode": {
            "detail": false,
            "audit": false,
            "position_observe": false,
            "background_measured": bg_measured_state,
            "runner": "gom_m2_1_owned_freight_t2_off.gd",
        },
    }
    write(header)

    for i in count:
        var step: Dictionary = m.advance(false, "", false)
        if not step.get("ok", false) or not m.valid_funds(w._market_trial_funds()):
            push_error("t2_off stopped at day %d: %s %s" % [w.day, str(m.stopped), str(m.relay.error)])
            out.close()
            scene.free()
            quit(1)
            return
        if m.position_observe:
            push_error("t2_off position_observe unexpectedly turned on")
            out.close()
            scene.free()
            quit(1)
            return
        var row: Dictionary = frame()
        row.merge({
            "shipment": m.background.shipment,
            "received": m.background.arrival,
        })
        write(row)
        print("DAY ", w.day, " parents ", m.relay.snapshot().size())

    write({"complete": true, "day": w.day, "rng": randi()})
    out.close()
    print("autonomy PASS ", w.day)
    scene.free()
    quit(0)
