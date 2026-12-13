extends SceneTree


func _initialize():
    call_deferred("test")


func test():
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    root.add_child(scene)
    var m = scene.market
    var w: World = scene.world
    assert(m.ready() and w.day == 119 and w.products.size() == 82)
    assert(not w.pay_maintenance(1) and not w.pay_rumor(1) and not w.give_key_item("toll_pass_pilton"))
    assert(not w.apply_escort_offer_selection([]) and w.generate_rumors("RE0001").is_empty())
    assert(w.make_market_trial_checkpoint().is_empty() and not w.save_to_slot(1))
    assert(not w.prepare_market_trial_day(120).ok and not w.player_buy("PR001", 1))
    # Exercise MR4 view controls using the real MR4 owner.
    var ui = scene.get_node("SandboxView")
    assert(m.intel.market(w, "RE0004").status == "unobserved")
    ui._select_product("RE0001/free/PR001/sell")
    assert(not ui._confirm.disabled and ui._quote_details.text.contains("売買後"))
    ui._toggle_map()
    ui._select_city("RE0003")
    ui._prepare_move()
    assert(not ui._move.disabled and ui._confirm.disabled)
    ui._toggle_map()
    assert(ui._city == w.player.city)
    var key := "RE0001/free/PR001/sell"
    var q: Dictionary = m.quote(key, 1)
    assert(q.limit >= 1)
    for invalid in [0, -1, 1.0, NAN, 500]:
        assert(m.quote(key, invalid).is_empty())
    var goods: Dictionary = m._goods(q)
    assert(goods.cargo.PR001 == 1 and goods.stock.RE0001.PR001.qty == w.stock.RE0001.PR001.qty - 1)
    assert(w.player.cargo.is_empty() and w.player.cash == 500)
    var a: Dictionary = m._goods(q)
    var b: Dictionary = m._goods(q)
    assert(m._replan(a, q) and m._replan(b, q, true))
    for field in ["book", "offers", "external", "changes"]:
        assert(a[field] == b[field], field)
    assert(a.scans == 1 and b.scans == 24)
    var snapshot := w.stock.duplicate(true)
    for fault in ["goods", "finance", "forecast", "commit"]:
        assert(not m.trade(q, fault) and w.stock == snapshot and m.revision == 0)
    assert(m.trade(q) and not m.trade(q))
    assert(w.player.cargo.PR001 == 1 and w.player.cash == 500 - q.price)
    assert(m.quote(key, 1).remaining == q.remaining - 1)
    assert(m.valid_funds(w._market_trial_funds()))
    assert(w.routes.size() == 30 and w.player.key_items.is_empty())
    for r in w.routes:
        for c in [r.from, r.to]:
            var dest = r.from if c == r.to else r.to
            for n in [0, 20, 40]:
                var fees = m.route(c, dest, n)
                var mult = w.rank_travel_multipliers[w.cities[dest].legacy_rank]
                assert(fees.travel == r.days * w.travel_cost_per_day * mult)
                assert(fees.tax == n * w.travel_tax_per_cap * mult)
                assert(fees.toll == r.toll and fees.days == r.days)
    var move = m.move_quote("RE0003")
    w.player.key_items = {"toll_pass_pilton": 2, "guild_permit_father": 1}
    assert(m.move_quote("RE0003").tax_mult == 0.9 and not m.depart(move))
    w.player.key_items.clear()
    var balance = w.player.cash
    assert(not m.depart(move, "commit") and m.depart(move) and not m.depart(move))
    assert(is_equal_approx(w.player.cash, balance - move.total) and m.quote(key, 1).is_empty())
    assert(m.advance(false, "", true).ok and w.day == 120 and w.player.city == "RE0003")
    assert(ui._guide.step == 6 and scene.ledger.revision == m.revision)
    assert(m.valid_funds(w._market_trial_funds()) and not m.move_quote("RE0001").is_empty())
    assert(m.intel.market(w, "RE0004").status == "first_report_pending")
    assert(m.intel.market(w, "RE0001").source == "visit")
    ui._direction.current_tab = 1
    ui._select_product("PR001")
    assert(ui._quote_details.text.contains("手取") or ui._quote_details.text.contains("買い手"))
    print("MR4 OK")
    scene.free()
    quit()
