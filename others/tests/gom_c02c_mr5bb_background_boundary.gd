extends "res://others/tests/gom_c02c_mr5b1_carrier_run.gd"


func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    root.add_child(scene)
    w = scene.world
    m = scene.market
    assert(m.ready() and scene.background == "background_v1")
    var bg = m.background
    var road: String = bg.roads.keys()[0]
    var rank2: int = bg.roads[road].rank2
    for total in [79, 80, 160]:
        bg.ticks[road] = total - 2 * rank2
        var q: Dictionary = bg.quotas(119)
        assert(q.slots.get(road,0) == total / 80 and q.ticks[road] == total % 80)
    bg.ticks[road] = 0
    for i in 3:
        assert(m.advance().ok)
    var quote: Dictionary = m.move_quote("RE0002")
    assert(not quote.is_empty())
    var before: int = m.serial
    var snapshot := digest()
    for factor in [1, 2, 4]:
        var slots: Dictionary = bg.quotas(w.day, factor).slots
        var selection: Dictionary = bg.select_jobs(m, slots)
        assert(digest() == snapshot)
        print("Day122 common starting ticks, factor ", factor, " lanes ", slots.size(), " jobs ", selection.jobs.size())
    assert(m.advance(false, "production").is_empty())
    assert(w.day == 122 and bg.last_day == 122 and bg.cargo.size() > 0)
    assert(not m.stopped.is_empty() and before + 1 == m.serial)
    var after := digest()
    assert(not m.depart(quote) and m.advance().is_empty() and not bg.process(m,false))
    assert(digest() == after and m.valid_funds(w._market_trial_funds()))
    assert(not w.save_to_slot(1) and not w.restore_market_trial_checkpoint({}).ok)
    print("boundary OK ", w.day, " ", randi())
    scene.free()
    quit()
