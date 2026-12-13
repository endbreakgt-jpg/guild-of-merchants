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
    assert(not w.load_from_slot(1) and not w.restore_market_trial_checkpoint({}).ok)
    assert(not m._quote_for("NPC01", "RE0001/free/PR001/sell", 1).size())
    if test == "A03":
        shortage()
    if test == "A04":
        roads()
    if test == "A08":
        await interface_test()
    if test == "public":
        public_purchase()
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


# Isolated opening fixtures. No changes to the trial or playtest initial state.
func cargo_fixture(npc: Dictionary, pid: String, n: int):
    npc.cargo[pid] = n
    var lots = m.lots if npc == w.player else m.npc_lots[npc.id]
    lots[pid] = [{"city": npc.city, "cost": 1.0, "quantity": n, "day": 119}]


func shortage():
    var npc = w.traders[0]
    w.player.city = "RE0003"
    npc.city = w.player.city
    var key := "RE0003/household/PR061/buy"
    var rival := "RE0003/industry:RE0003:FRAGRANCE/PR061/buy"
    cargo_fixture(w.player, "PR061", 1)
    cargo_fixture(npc, "PR061", 2)
    m.npc_lots[npc.id].PR061[0].quantity = 1
    m.npc_lots[npc.id].PR061.append({"city": npc.city, "cost": 2.0, "quantity": 1, "day": 119})
    var price = m.quote(key, 1).price
    var balance = maxf(price, m.quote(rival, 1).price)
    w.city_private.RE0001 += w.city_private.RE0003 - balance
    w.city_private.RE0003 = balance
    m.core._fixed_funds = w._market_trial_funds().duplicate(true)
    var old = m.quote(key, 1)
    var other = m.quote(rival, 1)
    assert(old.limit == 1 and other.limit == 1)
    m.active_id = npc.id
    var q = m._quote_for(npc.id, key, 1)
    var a = m._goods(q)
    var b = m._goods(q)
    assert(m._replan(a, q) and m._replan(b, q, true))
    assert(a.scans == 1 and b.scans == 24 and a.book == b.book and a.offers == b.offers)
    assert(m._trade_for(npc.id, q))
    assert(m.npc_events.back().fifo[0].cost == 1 and m.npc_lots[npc.id].PR061[0].cost == 2)
    assert(npc.cargo.PR061 == 1 and w.player.cargo.PR061 == 1)
    m.active_id = ""
    assert(not m.trade(old) and not m.trade(other))
    assert(m.quote(key, 1).is_empty() and m.quote(rival, 1).limit == 0)
    assert(m.valid_funds(w._market_trial_funds()) and m.serial == 1 and m.revision == 0)


func roads():
    var npc = w.traders[0]
    m.active_id = npc.id
    var boundaries := 0
    for road in w.routes:
        for c in [road.from, road.to]:
            var dest = road.from if road.to == c else road.to
            if w.cities[c].province != "Pilton":
                continue
            npc.city = c
            if w.cities[dest].province != "Pilton":
                assert(m._move_for(npc.id, dest).is_empty() and not m.route(c, dest, 0).is_empty())
                boundaries += 1
            else:
                for n in [0, 16, 30]:
                    assert(m.route(c, dest, n, npc.id) == m.route(c, dest, n))
    assert(boundaries > 0)
    npc.city = "RE0001"
    npc.key_items = {"toll_pass_pilton": 2, "guild_permit_father": 1}
    assert(m.route(npc.city, "RE0002", 16, npc.id).tax_mult == 0.9)
    assert(m.route(npc.city, "RE0002", 16).tax_mult == 1.0)
    w.player.cash += npc.cash
    npc.cash = 0.0
    var trip = m._move_for(npc.id, "RE0002")
    assert(not m._depart_for(npc.id, trip) and not npc.enroute and m.serial == 0)
    m.active_id = ""
    w.player.cash -= 200
    npc.cash = 200.0
    assert(m.advance(false, "orders").is_empty() and m.decisions.is_empty() and w.day == 119)


func interface_test():
    var ui = scene.get_node("SandboxView")
    assert(ui._guide.step == 6 and not ui._guide.target.visible)
    root.size = Vector2i(1280, 720)
    for i in 8:
        ui._day.pressed.emit()
        ui._day.pressed.emit()
        while ui._busy:
            await process_frame
        assert(w.day == 120+i and scene.ledger.lines.size() == i+1)
        assert(scene.ledger.profit() == 0 and w.player.cash == 500 and ui.size == Vector2(1920,1080))
        var current = m.intel.market(w, ui._city)
        for item in ui._market.get_root().get_children():
            assert(item.get_text(2) == str(current.rows[item.get_metadata(0)].qty))
    assert(m.serial > m.revision and not ui._day.disabled)


func public_purchase():
    for i in 8:
        assert(m.advance().ok)
    var npc = w.traders[0]
    npc.city = "RE0003"
    npc.enroute = false
    npc.dest = ""
    npc.arrival_day = 0
    m.active_id = npc.id
    cargo_fixture(npc, "PR016", 1)
    var key := "RE0003/public/PR016/buy"
    var q = m._quote_for(npc.id, key, 1)
    var funds = w.cities.RE0003.funds
    w.cities.RE0003.funds = q.gross - q.tax * 0.5
    assert(m._quote_for(npc.id, key, 1).limit == 0)
    w.cities.RE0003.funds = funds
    assert(m._trade_for(npc.id, q))
    assert(is_equal_approx(w.cities.RE0003.funds, funds-q.gross+q.tax))
    npc.city = "RE0001"
    cargo_fixture(npc, "PR015", 1)
    q = m._quote_for(npc.id, "RE0001/household/PR015/buy", 1)
    assert(not q.registered and not m._trade_for(npc.id, q, "register"))
    assert(m._trade_for(npc.id, q) and w.get_market_trial_price_history(npc.city, "PR015").size() == 1)
