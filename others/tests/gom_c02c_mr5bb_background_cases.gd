extends "res://others/tests/gom_c02c_mr5b1_carrier_run.gd"
const BG = preload("res://scripts/mr5bb_background.gd")
var bg


func play():
    for pair in [["off","background_v1"], ["profit_v1","background_v1"], ["carrier_v1","bad"]]:
        var invalid = load("res://scenes/mr4_sandbox.tscn").instantiate()
        invalid.competition = pair[0]
        invalid.background = pair[1]
        root.add_child(invalid)
        assert(invalid.world == null and not invalid.startup_error.is_empty())
        invalid.free()
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.competition = "carrier_v1"
    scene.background = "background_v1"
    scene.render = false
    root.add_child(scene)
    w = scene.world
    m = scene.market
    bg = m.background
    assert(m.ready() and not w.save_to_slot(1) and not w.restore_market_trial_checkpoint({}).ok)
    assert(bg.roads.size() == 30 and w.traders.size() == 9)
    var ranks := 0
    var weighted := 0
    for road in bg.roads.values():
        ranks += road.rank2
        weighted += road.rank2 * road.days
    assert(ranks == 246 and weighted == 427)
    for factor in [1,2,4]:
        var trial := BG.new()
        assert(trial.configure(w))
        var n := 0
        for day in range(119,239):
            var quota := trial.quotas(day, factor)
            for x in quota.slots.values():
                n += x
            trial.ticks = quota.ticks
            trial.last_day = day
            assert(trial.quotas(day).is_empty())
            for t in trial.ticks.values():
                assert(t >= 0 and t < 80)
        assert(n == {1:364, 2:738, 4:1476}[factor])
    var a := {"issued":5,"buy_id":2,"src":"x","route":"a","buy":"p","sell":"x","payer":"cash","ask":2}
    var b := a.duplicate()
    b.merge({"issued":4,"buy_id":3,"buy":"q","sell":"y","src":"y"},true)
    var c := a.duplicate()
    c.merge({"buy_id":1,"route":"b","buy":"z","ask":10},true)
    var left := {"x":4,"y":3,"p":4,"q":3,"z":9}
    var slots := {"a":4,"b":1}
    var chosen := BG.allocate([a,b,c], slots, left, {"cash":6})
    assert(chosen == [a,b] and a.quantity == 2 and b.quantity == 1 and slots.a == 1)
    print("A01 A02 OK")
    for i in 3:
        assert(m.advance().ok)
    assert(bg.last_day == 121 and bg.cargo.is_empty())
    var proposal: Dictionary = bg.select_jobs(m, bg.quotas(w.day).slots)
    assert(proposal.jobs.size() > 1)
    var seq: int = m.core._purpose_book.next_reservation
    for j in proposal.jobs:
        j["job_id"] = seq
        seq += 1
    compare(proposal.jobs,false)
    failures(false)
    assert(bg.process(m,false) and not bg.process(m,false))
    assert(not bg.cargo.is_empty() and m.valid_funds(w._market_trial_funds()))
    var key = bg.cargo.keys()[0]
    var saved = bg.cargo[key]
    bg.cargo.erase(key)
    assert(not m.valid_funds(w._market_trial_funds()))
    bg.cargo[key] = saved
    var daily: Dictionary = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
    assert(daily.ok)
    w._adopt_market_day(daily)
    m._freeze()
    var due: Array = bg.cargo.values().filter(func(j): return j.eta == w.day)
    assert(not due.is_empty())
    compare(due,true)
    failures(true)
    assert(bg.process(m,true) and not bg.process(m,true) and m.valid_funds(w._market_trial_funds()))
    print("A03 A04 OK ", w.day, " ", randi())
    scene.free()
    quit()


func failures(delivery: bool):
    var before := digest()
    for fault in ["goods","finance","receipt","forecast","commit"]:
        assert(not bg.process(m,delivery,fault))
        assert(before == digest())


func compare(jobs: Array, delivery: bool):
    var trip := {"background":true,"src":jobs[0].src,"dest":jobs[0].dest,"jobs":jobs}
    var x: Dictionary = m.dispatch._market(m,trip,delivery,"")
    var y: Dictionary = m.dispatch._market(m,trip,delivery,"",true)
    assert(x.scans < 24 and y.scans == 24 and x.purpose.rows == y.purpose.rows)
    for key in ["book","stock","price","external","offers","closed"]:
        assert(x[key] == y[key], key)
    for city in x.deferred:
        assert(x.deferred[city] == y.deferred[city])
