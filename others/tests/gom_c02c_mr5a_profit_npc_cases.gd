extends SceneTree

const Policy = preload("res://scripts/mr5a_profit.gd")
const Scene = preload("res://scenes/mr4_sandbox.tscn")
var scene
var m
var w
var notifications := 0

func _initialize():
    run.call_deferred()

func run():
    var test := OS.get_cmdline_user_args()[0]
    if test == "A01":
        var bare := World.new()
        assert(not bare.select_mr4_sandbox(root).ok)
        bare.free()
        for mode in ["bad", "off"]:
            scene = Scene.instantiate()
            scene.competition = mode
            root.add_child(scene)
            if mode == "bad":
                assert(scene.market == null and scene.startup_error != "")
            else:
                assert(scene.world.traders.is_empty() and scene.market.valid_funds(scene.world._market_trial_funds()))
            scene.free()
    scene = Scene.instantiate()
    scene.competition = "profit_v1"
    root.add_child(scene)
    m = scene.market
    w = scene.world
    scene.competition = "off"
    assert(m.ready() and m.competing and scene.competition == "profit_v1")
    assert(w.day == 119 and w.traders.size() == 3 and w.cities.size() == 24)
    assert(not w.save_to_slot(1) and w.make_market_trial_checkpoint().is_empty())
    for npc in w.traders:
        assert(npc.cash == 200 and npc.cap == 30 and npc.city == m.HOMES[npc.id])
    assert(m.valid_funds(w._market_trial_funds()))
    if test == "A02":
        common()
    if test == "A05":
        information()
    if test == "A06":
        policy()
    if test == "A07":
        daily()
    print(test, " OK ", randi())
    scene.free()
    quit()


func common():
    var npc = w.traders[0]
    npc.city = "RE0001"
    var key := "RE0001/free/PR001/sell"
    var q = m.quote(key, 2)
    w.world_updated.connect(func():
        notifications += 1
        assert(not m.ready()))
    assert(m._quote_for("NPC02", key, 1).is_empty())
    m.active_id = "NPC02"
    var n = m._quote_for(npc.id, key, 2)
    assert(n.price == q.price and n.limit == 3 and not m._trade_for(npc.id, q))
    for bad in [0, -1, 1.2, NAN, 31]:
        assert(m._quote_for(npc.id, key, bad).is_empty())
    for fault in ["goods", "finance", "register", "forecast", "commit"]:
        assert(not m._trade_for(npc.id, n, fault) and m.serial == 0 and npc.cash == 200)
    assert(m._trade_for(npc.id, n) and npc.cash == 180 and m.used(npc.id) == 16)
    assert(m._quote_for(npc.id, key, 1).remaining == q.remaining - 2)
    assert(not m._trade_for(npc.id, n) and m.log_rows.is_empty())
    var trip = m._move_for(npc.id, "RE0002")
    assert(trip.total == m.route("RE0001", "RE0002", 16).total)
    assert(not m._depart_for(npc.id, trip, "commit") and m._depart_for(npc.id, trip))
    assert(m._quote_for(npc.id, key, 1).is_empty() and not m._depart_for(npc.id, trip))
    m.active_id = ""
    assert(not m.trade(q) and notifications == 0)
    assert(m.trade(m.quote(key, 1)) and notifications == 1)
    assert(m.valid_funds(w._market_trial_funds()))


func information():
    var npc = w.traders[0]
    var before = m._payload(npc.id)
    var other = "RE0001"
    assert(before.neighbors[other].source == "unknown" and before.neighbors[other].rows.is_empty())
    var key = "RE0001/free/PR001/sell"
    var offer = m.core._regional_offers[key]
    offer.price += 50
    w.stock[other].PR001.qty += 1
    w.city_private[other] -= 10
    assert(before == m._payload(npc.id))
    assert(Policy.choose(before) == Policy.choose(m._payload(npc.id)))
    offer.price -= 50
    w.stock[other].PR001.qty -= 1
    w.city_private[other] += 10
    var reader = m.npc_intel[npc.id]
    var ctx = reader.context(w, npc)
    ctx.day = 120
    reader.completed_day(ctx)
    assert(reader.market(ctx, other).status == "first_report_pending")
    ctx.day = 127
    reader.completed_day(ctx)
    assert(reader.market(ctx, other).age == 7 and reader.market(ctx, other).source == "weekly")
    assert(m.npc_intel.NPC04.known(w, w.traders[1], other).source == "unknown")
    var visiting = npc.duplicate(true)
    visiting.city = other
    ctx.player = visiting
    reader.visit(ctx)
    ctx.player = npc
    assert(reader.market(ctx, other).source == "visit")
    ctx.day = 141
    assert(reader.market(ctx, other).status == "expired")


func policy():
    var data = m._payload("NPC02")
    var first = Policy.choose(data)
    assert(first.reason == "explore" and first == Policy.choose(data))
    for dest in data.neighbors:
        data.neighbors[dest].visited = data.day
    assert(Policy.choose(data).reason == "wait")
    data.cash = 0
    assert(Policy.choose(data).reason == "immobile")
    data.cash = 200
    var info = data.neighbors[first.dest]
    info.source = "visit"
    info.observed = 118
    info.received = 118
    data.local.clear()
    for pid in ["a", "b", "c", "d"]:
        data.sizes[pid] = 1
        data.local[pid] = {"side": "sell", "price": 1, "qty": 3, "pid": pid}
        info.rows[pid] = {"side": "buy", "price": 20, "qty": 2, "pid": pid}
    var plan = Policy.choose(data)
    assert(plan.cart.size() == 3 and plan.cart[0].key == "a" and plan.cart[0].count == 2)
    data.cargo = {"a": 3}
    data.used = 3
    assert(Policy.choose(data).cart[0].key == "b")


func daily():
    assert(scene.get_node("SandboxView")._guide.step == 6)
    assert(m.depart(m.move_quote("RE0002")))
    for i in 4:
        assert(m.advance().ok)
        assert(m.decisions.size() == 3 and m.decisions[0].actor == m.HOMES.keys()[i % 3])
        assert(scene.ledger.lines.size() == i + 2 and scene.ledger.purchases == 0)
    assert(w.player.city == "RE0002" and not w.player.enroute)
    assert(m.advance(false, "npc").is_empty() and not m.ready())
    var serial = m.serial
    assert(m.advance().is_empty() and m.serial == serial and w.day == 124)
