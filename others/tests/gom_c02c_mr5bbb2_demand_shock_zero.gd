extends "res://others/tests/gom_c02c_mr5bbb2_demand_shock_cases.gd"

# Zero demand is tested on a private catalog copy, never in the economy run.
func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.competition = "carrier_v1"
    scene.background = "background_v1"
    scene.render = false
    root.add_child(scene)
    m = scene.market
    w = scene.world
    projection_checks()
    var trial = m.core._household.with_ale_factor(3)
    trial._catalog = trial._catalog.duplicate(true)
    for plan in trial._catalog.plans["RE0003:DG10"].tiers.values():
        plan.u0 = 0.0
    var result = trial.get_price_projection({"RE0003":{"PR007":18.0}})
    assert(result.ok and result.quantities.RE0003.get("PR007",0.0) == 0.0)
    for row in result.classes["RE0003:DG10"].values():
        assert(row.u == 0.0 and row.shares.values().all(func(x): return x == 0.0))
    var quote = m.quote("RE0001/free/PR001/sell",1)
    var local = m._goods(quote)
    var full = m._goods(quote)
    assert(m._replan(local,quote) and m._replan(full,quote,true))
    for key in ["book","offers","external","closed"]:
        assert(local[key] == full[key])
    assert(m.trade(quote) and not m.trade(quote))
    var state = m.core._household
    assert(m.advance(false,"commit").is_empty())
    assert(w.day == 119 and m.core._household == state and m.background.last_day == 119)
    assert(not m.background.process(m,false) and m.advance().is_empty())
    print("zero PASS ",randi())
    scene.free()
    quit()
