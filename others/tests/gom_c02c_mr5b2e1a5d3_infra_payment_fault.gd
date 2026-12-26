extends "res://others/tests/gom_c02c_mr5b2e1a5a_infra_transport.gd"


func _pay_snapshot(m) -> PackedByteArray:
    var b = m.background
    return var_to_bytes([
        m.w.stock, m.w.price, m.w._market_trial_funds(), m.core._purpose_book,
        m.core._purpose.rows, m.core._regional_offers, b.cargo, b.ticks,
        b.origin_ledger, b.ages, b.shipment, b.arrival, b.last_day, m.serial,
    ])


func _dump_row(file: FileAccess, m, is_init: bool) -> void:
    var b = m.background
    var rec := {
        "day": m.w.day,
        "funds": m.w._market_trial_funds(),
        "stock": m.w.stock,
        "bg": b.cargo,
        "receipts": m.core._purpose_book.reservations,
        "fleet": m.w.traders,
    }
    if is_init:
        rec["initial"] = true
        rec["payment_mode"] = b.payment_mode
        rec["queue_mode"] = b.queue_mode
    else:
        rec["shipment"] = b.shipment
        rec["received"] = b.arrival
        rec["arrivals"] = m.dispatch.arrivals
        rec["npc"] = m.npc_events
        rec["contracts"] = m.relay._parents
        rec["events"] = m.relay._events
    file.store_line(JSON.stringify(rec))


func run() -> void:
    var args := OS.get_cmdline_user_args()
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    if args.has("--expect-reject"):
        assert(scene.startup_error == "invalid infrastructure configuration" and scene.market == null)
        scene.free()
        print("5d3 REJECT PASS")
        quit()
        return

    var m = scene.market
    var b = m.background
    assert(b is Infra and b.origin_mode and b.queue_mode == "i7" and b.unit_ticks == 16 and b.preserve)
    var expect_dispatch := args.has("--mr5b2e1a5d3=dispatch")
    assert(b.dispatch_payment == expect_dispatch)
    if expect_dispatch:
        assert(b.payment_mode == "dispatch")
    else:
        assert(b.payment_mode == "arrival")

    # Optional independent JSONL trace for Python auditor (outside Git)
    var trace_path := ""
    for a in args:
        if a.begins_with("--trace="):
            trace_path = a.trim_prefix("--trace=")
    var trace_file: FileAccess = null
    if not trace_path.is_empty():
        trace_file = FileAccess.open(trace_path, FileAccess.WRITE)
        assert(trace_file != null, trace_path)
        _dump_row(trace_file, m, true)

    var saw_ship_fault := false
    var saw_deliver_fault := false
    var saw_dup_guard := false
    var saw_mode_tamper := false
    var saw_reserved_tamper := false

    for i in 12:
        var res: Dictionary = m.advance(true, "", true)
        assert(res.ok, str(res))
        assert(b.shipment.get("origin_unit") == "16ticks")
        if expect_dispatch:
            assert(b.shipment.get("payment_mode") == "dispatch")
            for k in b.cargo:
                assert(b.cargo[k].get("payment_mode") == "dispatch")
                assert(b.cargo[k].reserved_goods == 0.0)
        else:
            assert(not b.shipment.has("payment_mode"))
            for k in b.cargo:
                assert(b.cargo[k].reserved_goods == b.cargo[k].goods)
        if trace_file != null:
            _dump_row(trace_file, m, false)
        assert(m.valid_funds(m.w._market_trial_funds()))

        # Test delivery fault injection once we have a real arriving unit on day+1
        if not saw_deliver_fault and not b.cargo.is_empty():
            var has_due := false
            for k in b.cargo:
                if b.cargo[k].state == "transit" and b.cargo[k].edge_eta == m.w.day + 1:
                    has_due = true
                    break
            if has_due:
                # Advance clock inside isolated check on next day boundary
                var saved_day: int = m.w.day
                m.w.day += 1
                var d_before := _pay_snapshot(m)
                for fault in ["finance", "receipt", "forecast", "goods"]:
                    assert(not b.process(m, true, fault))
                    assert(d_before == _pay_snapshot(m))
                # Inject mode mismatch & reserved_goods tamper on live cargo -> ZERO partial update!
                var tkey: String = b.cargo.keys()[0]
                var orig_mode: String = b.cargo[tkey].get("payment_mode", "")
                var has_pm: bool = b.cargo[tkey].has("payment_mode")
                var orig_rg: float = b.cargo[tkey].reserved_goods
                if expect_dispatch:
                    b.cargo[tkey]["payment_mode"] = "arrival"
                else:
                    b.cargo[tkey]["payment_mode"] = "dispatch"
                var t_snap1 := _pay_snapshot(m)
                assert(not b.process(m, true))
                assert(t_snap1 == _pay_snapshot(m))
                if has_pm:
                    b.cargo[tkey]["payment_mode"] = orig_mode
                else:
                    b.cargo[tkey].erase("payment_mode")
                saw_mode_tamper = true

                if expect_dispatch:
                    b.cargo[tkey].reserved_goods = b.cargo[tkey].goods
                else:
                    b.cargo[tkey].reserved_goods = 0.0
                var t_snap2 := _pay_snapshot(m)
                assert(not b.process(m, true))
                assert(t_snap2 == _pay_snapshot(m))
                b.cargo[tkey].reserved_goods = orig_rg
                saw_reserved_tamper = true

                # Restore day so next m.advance() proceeds cleanly
                m.w.day = saved_day
                saw_deliver_fault = true

    # Exact cash boundary & same-day buy/sell cash non-reuse check (read-only/restored before commit)
    _verify_same_day_cash_isolation(m, b)

    # Shipment fault injection + recovery + duplicate shipment guard + save compatibility
    var before := _pay_snapshot(m)
    for fault in ["finance", "receipt", "forecast", "goods"]:
        assert(not b.process(m, false, fault))
        assert(before == _pay_snapshot(m))
    saw_ship_fault = true

    # Recovery after fault injection: normal shipment succeeds ONCE
    assert(b.process(m, false))
    var after_ship := _pay_snapshot(m)
    # Duplicate shipment call on already-processed day -> rejected with ZERO partial update
    assert(not b.process(m, false))
    assert(after_ship == _pay_snapshot(m))
    saw_dup_guard = true

    assert(not m.w.save_to_slot(1) and m.w.get_slot_summary(1).status == "unsupported")
    if trace_file != null:
        trace_file.close()

    assert(saw_ship_fault and saw_deliver_fault and saw_dup_guard and saw_mode_tamper and saw_reserved_tamper)
    scene.free()
    print("5d3 FAULT PASS ", b.payment_mode)
    quit()


func _verify_same_day_cash_isolation(m, b) -> void:
    # Verify exact vs 0.01G-short cash using Plan.plan() directly on the real world state
    var w: World = m.w
    var plan = b.planner
    var cap_view := {}
    var buyer_key := ""
    var seller_key := ""
    var buy_price := 0.0
    var sell_price := 0.0
    var pid := ""
    for k in m.core._purpose_book.open:
        var o: Dictionary = m.core._purpose_book.open[k]
        if not b.goods_filter.has(o.pid):
            continue
        if o.side == "buy" and buyer_key.is_empty() and o.purpose != "public":
            buyer_key = k
            pid = o.pid
            buy_price = float(m.core._regional_offers[k].price)
        elif o.side == "sell" and o.purpose == "free" and o.pid == pid and seller_key.is_empty():
            seller_key = k
            sell_price = float(m.core._regional_offers[k].price)
    if not buyer_key.is_empty() and not seller_key.is_empty():
        var bo: Dictionary = m.core._purpose_book.open[buyer_key]
        var so: Dictionary = m.core._purpose_book.open[seller_key]
        if bo.city != so.city:
            var path: Dictionary = plan.paths.get(so.city, {}).get(bo.city, {})
            if not path.is_empty():
                var need_cash: float = sell_price + 0.05 * int(b.goods_filter[pid]) * path.root_days
                if need_cash <= buy_price:
                    var orig_cash: float = w.city_private[bo.city]
                    # 0.01G short -> cannot buy (and cannot borrow future same-batch sale income)
                    w.city_private[bo.city] = maxf(0.0, need_cash - 0.01)
                    var short_res: Dictionary = plan.plan(m, b.goods_filter, {}, {}, {}, {}, 16, true, b.origin_ledger)
                    assert(not short_res.is_empty() and int(short_res.skipped.funds) >= 1)
                    # Exact cash -> affordable
                    w.city_private[bo.city] = need_cash
                    var exact_res: Dictionary = plan.plan(m, b.goods_filter, {}, {}, {}, {}, 16, true, b.origin_ledger)
                    assert(not exact_res.is_empty())
                    w.city_private[bo.city] = orig_cash
    assert(m.valid_funds(w._market_trial_funds()))
