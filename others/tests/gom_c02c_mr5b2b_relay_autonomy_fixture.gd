extends "res://others/tests/gom_c02c_mr5b2b_relay_autonomy_run.gd"


# Artificial received report and rear placement; real orders, real NPC phase.
func play():
    var args := OS.get_cmdline_user_args()
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    var r = m.relay
    # Use a real source and destination at the initial market boundary.
    # The rotation starts with NPC09 on Day119, then NPC01/02/03.
    # Move NPC09 to a source with an eligible empty partner for this fixture
    # by instead using the Day120 morning after a core update.
    var step = m.core.prepare(w.day+1,w.stock,w.price,w._market_trial_funds(),{},false,"")
    assert(step.ok)
    w._adopt_market_day(step)
    m._freeze()
    var rear: Dictionary = m._actor("NPC09")
    var debt := args.has("debt_late") or args.has("debt_early") or args.has("debt_moving")
    var blocked := args.has("blocked") or debt
    var same := args.has("same") or blocked
    rear.city = "RE0015" if same else "RE0013"
    if same:
        # Limit artificial available depots to the actual target of the 4-day empty route.
        for city in r._depots:
            if city != "RE0012":
                r._depots[city].capacity = 0
    var reader = m.npc_intel.NPC03
    var report: Dictionary = reader._observe(w,"RE0014")
    report.observed_day = w.day-1
    report.received_day = w.day
    reader._visits.RE0014 = report
    var probe = preload("res://scripts/mr5b_relay_policy.gd")
    m._npc_phase = true
    m.active_id = "NPC03"
    m._turns = {"NPC03":"active"}
    var data = probe.payload(m,"NPC03")
    var selection = probe.choose(data)
    print("fixture candidates ",selection.candidates.size()," ", selection.counts)
    if not selection.candidates.is_empty():
        print("best ",selection.candidates[0])
    assert(not selection.candidates.is_empty())
    var candidate: Dictionary = selection.candidates[0]
    var signature := JSON.stringify(frame(),"",true,true)
    assert(not r.try_candidate(m,candidate).ok)
    m._auto_candidate = candidate
    m._auto_serial = m.serial
    assert(not r.try_candidate(m,candidate.duplicate(true)).ok)
    m._auto_serial -= 1
    assert(not r.try_candidate(m,candidate).ok)
    m._auto_serial = m.serial
    var price: float = m.core._regional_offers[candidate.request.buy].price
    m.core._regional_offers[candidate.request.buy].price = price*0.5
    assert(probe.choose(probe.payload(m,"NPC03")) == selection)
    assert(r.try_candidate(m,candidate).reason=="bid")
    m.core._regional_offers[candidate.request.buy].price = price
    candidate.buy_id += 1
    assert(r.try_candidate(m,candidate).reason=="stale")
    candidate.buy_id -= 1
    assert(JSON.stringify(frame(),"",true,true)==signature)
    for fault in ["finance","goods","receipt","forecast","commit"]:
        var denied = r.try_candidate(m,candidate,fault)
        assert(not denied.ok and denied.fatal and JSON.stringify(frame(),"",true,true)==signature)
    m._auto_candidate = {}
    m._auto_serial = -1
    m._npc_phase = false
    m.active_id = ""
    m._turns = {}
    out = FileAccess.open(args[0],FileAccess.WRITE)
    write({"initial":frame(),"master":m.core._metadata,"areas":m.areas,"settings":w._market_trial_options,
        "geo":JSON.stringify([w.cities,w.routes,w.city_ports,w._warehouse.definitions],"",true,true).sha256_text(),
        "fixture":true,"seed":40401})
    m.morning_book = {"orders":m.core._purpose_book.open,"offers":m.core._regional_offers}
    m.morning_stock = {"stock":w.stock,"rows":m.core._purpose.rows,"protection":m.core._external.protection}
    assert(m._morning(""))
    m.busy = false
    print("first decisions ",m.decisions.map(func(e): return [e.actor,e.reason,e.get("relay",{})]))
    assert(not r.snapshot().is_empty())
    if same:
        var p = r.snapshot().values()[0]
        assert(p.jobs[0].days==p.jobs[1].empty_days and p.hub=="RE0012")
    write(frame().merged({"npc":m.npc_events,"arrivals":m.dispatch.arrivals,"decisions":m.decisions,
        "shipment":{"jobs":[]},"received":{"jobs":[]},"flows":{},"us":0,"morning":opening()}))
    var end := w.day+20 if debt else w.day+12
    var reopen := 134 if args.has("debt_early") else (129 if args.has("debt_moving") else (130 if debt else 123))
    var recover := 132 if args.has("debt_early") else (131 if args.has("debt_moving") else 134)
    var transferred := 0.0
    var finance = preload("res://scripts/finance_system.gd")
    while w.day < end:
        if blocked and w.day+1==122:
            var p = r.snapshot().values()[0]
            var path: Array = p.jobs[1].empty_path
            m._adj = w.adj.duplicate(true)
            m._adj[path[1]].erase(path[2])
            m._adj[path[2]].erase(path[1])
        elif blocked and w.day+1==reopen:
            m._adj = w.adj
        # Real double-entry transfer, not destruction/creation of funds.
        var fixture_legs := []
        if debt and w.day+1>=130 and w.day+1<recover:
            var amount: float = w.city_private.RE0009
            if amount>0:
                fixture_legs.append(finance.leg(finance.private_account("RE0009"),finance.private_account("RE0001"),amount,"fixture"))
                transferred += amount
        elif debt and w.day+1==recover:
            fixture_legs.append(finance.leg(finance.private_account("RE0001"),finance.private_account("RE0009"),transferred,"fixture"))
        if not fixture_legs.is_empty():
            var prepared := finance._prepare_settlement(w,fixture_legs,{},false,false,true)
            assert(prepared.ok)
            m._settle(prepared.writes)
        var step2: Dictionary = m.advance(false,"",true)
        assert(step2.get("ok",false) and m.valid_funds(w._market_trial_funds()))
        if blocked and w.day==122:
            var p = r.snapshot().values()[0]
            assert(p.eta==null and p.jobs[1].empty_wait=="route")
        var forecast := {}
        if debt:
            forecast = check_debt(r.snapshot()[1],reopen,recover)
        write(frame().merged({"npc":m.npc_events,"arrivals":m.dispatch.arrivals,"flows":step2.flows,
            "decisions":m.decisions,"shipment":{"jobs":[]},"received":{"jobs":[]},"morning":opening(),"us":0,
            "fixture_legs":fixture_legs,"debt_forecast":forecast}))
        if r.snapshot().values()[0].state=="delivered":
            break
    assert(r.snapshot().values()[0].state=="delivered")
    write({"complete":true,"day":w.day,"rng":randi()})
    print("fixture PASS ",w.day)
    out.close()
    scene.free()
    quit()


# Inspect the actual reservation and the same receipt classifier used in the
# production local supply projection; assert exact expected date, not just equality.
func check_debt(p: Dictionary,reopen: int,recover: int) -> Dictionary:
    var receipts: Dictionary = m.core._purpose_book.reservations
    var rear: Dictionary = p.jobs[1]
    var day: int = w.day
    var delivery: int = maxi(reopen+2,recover)+3
    if day>=130 and day<recover:
        assert(not p.arrears.is_empty() and p.state=="stored" and p.slot=="occupied")
        assert(p.eta==null)
    if day>=recover:
        assert(p.arrears.is_empty())
    if day>=reopen:
        assert(rear.hub_eta==reopen+2)
    if day>=122 and (day<reopen or (day>=130 and day<recover)):
        assert(p.eta==null)
    elif day>=reopen:
        var expected: int = delivery if day>=recover else reopen+2+3
        assert(p.eta==expected)
    # In this variant debt arises with an already-known ETA and clears before
    # the arrival is processed. Both rent events must reproject the receipt.
    if reopen==129 and day in [130,131]:
        var rents: Array = m.relay.history().filter(func(e): return e.id==p.job_id and e.day==day and e.event=="rent")
        assert(rents.size()==1 and rents[0].scans==1)
        assert(rents[0].eta==p.eta and rents[0].receipt.eta==p.eta)
    if p.state=="delivered":
        assert(day==delivery and not receipts.has(str(p.job_id)))
        return {}
    var receipt: Dictionary = receipts[str(p.job_id)]
    assert(receipt.eta==p.eta and receipt.remaining==p.quantity)
    var forecast = preload("res://scripts/purpose_order_forecast.gd")._receipts(
        [receipt],day,90,{p.purpose:[]})[p.purpose]
    if p.eta==null:
        assert(forecast.unknown==p.quantity and forecast.valid==0 and forecast.scheduled.is_empty())
    else:
        assert(forecast.unknown==0 and forecast.valid==p.quantity
            and forecast.scheduled=={p.eta-day+1:p.quantity})
    print("debt day ",day," eta ",p.eta," rear ",rear.empty_state," hub ",rear.hub_eta," arrears ",p.arrears.size())
    return forecast
