extends "res://others/tests/gom_c02c_mr5b2b_relay_autonomy_run.gd"


# Artificial received report and rear placement; real orders, real NPC phase.
func play():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    var r = m.relay
    # Advance the real market only, then stage two idle carriers and one public visit.
    for i in 5:
        var step = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
        assert(step.ok)
        w._adopt_market_day(step)
        m._freeze()
    m._actor("NPC01").city = "RE0006"
    m._actor("NPC03").city = "RE0008"
    for city in r._depots:
        if city!="RE0008":
            r._depots[city].capacity = 0
    var reader = m.npc_intel.NPC01
    var report: Dictionary = reader._observe(w,"RE0013")
    report.observed_day = w.day-1
    report.received_day = w.day
    reader._visits.RE0013 = report
    var probe = preload("res://scripts/mr5b_relay_policy.gd")
    m._npc_phase = true
    m.active_id = "NPC01"
    m._turns = {"NPC01":"active"}
    var data = probe.payload(m,"NPC01")
    var key := "RE0013/industry:RE0013:TANNERY/PR010/buy"
    var offer: Dictionary = m.core._regional_offers[key]
    var row: Dictionary = m.core._purpose_book.open[key]
    var remaining := 1
    var limits := [41.01,47.0]
    if m.profit_mode=="guard_v1":
        remaining = 2
        limits = [36.0,37.0]
    if m.profit_mode=="off":
        limits = [36.0]
    row.open_qty = remaining
    offer.quantity = remaining
    m._auto_serial = m.serial
    for observed in limits:
        data.reports.RE0013.rows[key].price = observed
        var candidate := {}
        for entry in probe.choose(data).candidates:
            if entry.request.buy==key and entry.request.origin=="buy" and entry.request.second=="NPC03":
                candidate = entry
                break
        assert(candidate.request.quantity==3 and candidate.bid==observed and candidate.ask==24)
        m._auto_candidate = candidate
        offer.price = observed-0.01
        var before := state()
        assert(r.try_candidate(m,candidate).reason=="bid")
        assert(before==state())
        offer.price = 100.0
        before = state()
        var result = r.try_candidate(m,candidate)
        print(m.profit_mode," observed ",observed," ",result)
        if result.ok:
            var parent: Dictionary = r.snapshot()[result.id]
            var total: float = parent.price.goods+parent.price.costs
            print("total ",total)
            if m.profit_mode=="off":
                assert(parent.bid==100 and is_equal_approx(total,39.4) and total>observed)
                break
            assert(observed==limits[1] and total<=observed*remaining and parent.bid==observed)
            assert(result.quantity==remaining and result.requested==3 and m.valid_funds(w._market_trial_funds()))
            var args := OS.get_cmdline_user_args()
            if args[0].is_absolute_path():
                var file := FileAccess.open(args[0],FileAccess.WRITE)
                file.store_line(JSON.stringify([{"profit":m.profit_mode,"areas":m.areas},parent],"",true,true))
                file.close()
        else:
            assert(m.profit_mode!="off")
            assert(observed==limits[0] and result.reason in ["margin","floor_margin"])
            assert(before==state() and row.open_qty==remaining and offer.price==100)
    print("R1 PASS")
    scene.free()
    quit()


func state() -> String:
    var snapshot := frame()
    snapshot["hub"] = m.relay.capacity("RE0008")
    snapshot["serial"] = m.serial
    snapshot["next_reservation"] = m.core._purpose_book.next_reservation
    snapshot["assignments"] = [m.relay.assignment("NPC01"),m.relay.assignment("NPC03")]
    return JSON.stringify(snapshot,"",true,true)
