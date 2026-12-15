extends "res://others/tests/gom_c02c_mr5b1_carrier_run.gd"

var notices := 0


func projection_checks():
    var live = m.core._household
    var trial = live.with_ale_factor(3)
    var baseline = live.get_nominal_projection()
    for prices in [{},{"RE0003":{"PR007":72.0}},{"RE0003":{"PR007":4.5}}]:
        var old = live.get_price_projection(prices)
        var result = trial.get_price_projection(prices)
        assert(result.ok and trial.get_price_projection(prices) == result)
        for city in old.quantities:
            for p in old.quantities[city]:
                var k := 3 if city == "RE0003" and p == "PR007" else 1
                assert(absf(old.quantities[city][p]*k-result.quantities[city][p]) < 1e-8)
    for bad in [0,-1,NAN,INF]:
        assert(not trial.get_price_projection({"RE0003":{"PR007":bad}}).ok)
    assert(not trial.get_price_projection({"RE0003":{"unknown":1}}).ok)
    for stock in [0.0,0.1,100.0]:
        var result = trial.prepare_market_day(120,{"RE0003":{"PR007":stock,"PR015":10.0}})
        assert(result.ok and not result.candidate.prepare_market_day(120,{}).ok)
        var report = result.report
        var needed: float = report.desired_quantities.RE0003.PR007
        var used: float = report.flows.RE0003.get("PR007",{}).get("current_normal_used",0.0)
        assert(absf(used-minf(stock,needed)) < 1e-8)
        for row in report.classes["RE0003:DG10"].values():
            assert(row.deferred.closing == 0 and row.current.unmet >= 0)
            assert(row.current.substituted <= 0.6*(row.current.wanted-row.current.normal)+1e-8)
    assert(live.get_nominal_projection() == baseline and trial.get_nominal_projection() == baseline)


func boundary():
    var original := digest()
    var live = m.core._household
    var old: int = live.ale_factor
    for failure in ["production","household","purpose","orders","price","forecast","commit"]:
        var res = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,failure)
        if failure == "commit":
            # MR4 discards a fully prepared candidate before adoption on a commit fault.
            assert(res.ok and res.household.ale_factor != old)
        else:
            assert(not res.ok)
        assert(original == digest() and m.core._household == live and live.ale_factor == old)


func replan():
    var local := {"purpose":m.core._purpose.fork()}
    var full := {"purpose":m.core._purpose.fork()}
    var q := {"city":"RE0003","affected":["RE0001","RE0003","RE0007"]}
    var fresh = m._inputs(m.core._purpose,w.day)
    assert(fresh.demand.demand.RE0003.PR007.household == m._day_inputs.demand.demand.RE0003.PR007.household)
    assert(m._replan(local,q) and m._replan(full,q,true))
    assert(local.scans == 3 and full.scans == 24 and local.purpose.rows == full.purpose.rows)
    for key in ["book","offers","external","closed"]:
        assert(local[key] == full[key],key)
    for city in w.cities:
        assert(local.deferred.get(city,{}) == full.deferred.get(city,{}))


func play():
    root.size = Vector2i(1280,720)
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    var arg := "--mr5bbb2=ale_v1"
    assert(scene._ale([arg],1,"") == "invalid")
    scene.competition = "carrier_v1"
    scene.background = "background_v1"
    assert(scene._ale([arg],1,"rt01_v1") == "invalid")
    assert(scene._ale([arg],2,"") == "invalid")
    assert(scene._ale([arg,arg],1,"") == "invalid")
    assert(scene._ale(["--mr5bbb2=x"],1,"") == "invalid")
    assert(scene._ale(["--mr5bbb2=off"],2,"") == "off")
    root.add_child(scene)
    w = scene.world
    m = scene.market
    var ui = scene.get_node("SandboxView")
    assert(m.ready() and m.core._ale_trial and not m.core.enable_ale_trial(119))
    projection_checks()
    assert(m.depart(m.move_quote("RE0003")))
    for i in 4:
        await process_frame
    w.world_updated.connect(func(): notices += 1)
    while w.day < 145:
        var active: bool = w.day >= 134 and w.day < 144
        assert(ui._guide.message.text.contains("ale_v1 有効") == active)
        assert(m.core._household.ale_factor == (3 if active else 1))
        if w.day in [133,143]:
            boundary()
        if w.day in [134,144]:
            replan()
        var day: int = w.day
        ui._day.pressed.emit()
        ui._day.pressed.emit()
        while ui._busy:
            await process_frame
        assert(w.day == day+1 and notices == w.day-119 and m.ready())
    assert(w.player.city == "RE0003" and not w.save_to_slot(1))
    print("ale PASS ",w.day," ",randi())
    scene.free()
    quit()
