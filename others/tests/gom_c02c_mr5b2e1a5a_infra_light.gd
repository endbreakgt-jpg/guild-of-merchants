extends "res://others/tests/gom_c02c_mr5b2e1a2_carrier_position_run.gd"


func play():
    var args := OS.get_cmdline_user_args()
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    assert(m.ready() and m.background.coefficient()=="infra8" and not m.background.measured)
    out = FileAccess.open(args[0],FileAccess.WRITE)
    write({"initial":frame()})
    for i in int(args[1]):
        assert(m.advance(false,"",false).ok and m.valid_funds(w._market_trial_funds()))
        var row: Dictionary = frame()
        row.merge({"shipment":m.background.shipment,"received":m.background.arrival})
        write(row)
    write({"complete":true,"day":w.day,"rng":randi()})
    out.close()
    print("autonomy PASS ",w.day)
    scene.free()
    quit()
