extends "res://others/tests/gom_c02c_mr5b2e1a5a_infra_transport.gd"

const Config = preload("res://scripts/mr5b_infra_config.gd")


func _snap(m) -> PackedByteArray:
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
        rec["goods_mode"] = m.goods_selection
        if m.goods_selection == "goods18":
            rec["goods_ids"] = m.goods_ids
            rec["goods_csv"] = m.goods_csv_path
            rec["goods_csv_sha256"] = m.goods_csv_sha256
        rec["road_level_mode"] = m.road_level_mode
        if m.road_level_mode == "road10":
            rec["road_levels_csv"] = m.road_levels_csv_path
            rec["road_levels_csv_sha256"] = m.road_levels_csv_sha256
            rec["road_levels"] = m.road_levels.duplicate()
    else:
        rec["shipment"] = b.shipment
        rec["received"] = b.arrival
        rec["arrivals"] = m.dispatch.arrivals
        rec["npc"] = m.npc_events
        rec["contracts"] = m.relay._parents
        rec["events"] = m.relay._events
        rec["blocked_edges"] = b.shipment.get("blocked_edges", [])
        rec["origin_ticks"] = b.shipment.get("origin_ticks", {})
    file.store_line(JSON.stringify(rec))


func run() -> void:
    var args := OS.get_cmdline_user_args()
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    if args.has("--expect-reject"):
        assert(scene.startup_error == "invalid infrastructure configuration" and scene.market == null and scene.world == null)
        scene.free()
        print("5f1 REJECT PASS")
        quit()
        return

    var m = scene.market
    var b = m.background
    var expect_road10 := args.has("--mr5b2e1a5f1=road10")
    assert(b is Infra and b.origin_mode and b.queue_mode == "i7" and b.dispatch_payment)
    assert(m.goods_selection == "goods18" and b.goods_filter.keys() == Config.EXPECTED_18)
    if expect_road10:
        assert(m.road_level_mode == "road10" and b.road_level_mode == "road10")
        assert(m.road_levels_csv_path == Config.PATH_ROAD_LEVELS)
        assert(m.road_levels_csv_sha256.length() == 64)
        assert(m.road_levels.size() == 30)
        for rid in m.road_levels:
            assert(b.roads[rid].rank2 == 2 * int(m.road_levels[rid]), rid)
    else:
        assert(m.road_level_mode == "city_rank" and b.road_level_mode == "city_rank")
        assert(m.road_levels_csv_path.is_empty() and m.road_levels_csv_sha256.is_empty() and m.road_levels.is_empty())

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

    for _i in 12:
        var res: Dictionary = m.advance(true, "", true)
        assert(res.ok, str(res))
        for j in b.shipment.get("jobs", []):
            assert(b.goods_filter.has(j.pid), "out-of-scope good shipped: " + str(j.pid))
        assert(b.shipment.get("payment_mode") == "dispatch")
        for k in b.cargo:
            assert(b.cargo[k].get("payment_mode") == "dispatch" and b.cargo[k].reserved_goods == 0.0)
        if trace_file != null:
            _dump_row(trace_file, m, false)
        assert(m.valid_funds(m.w._market_trial_funds()))

        if not saw_deliver_fault and not b.cargo.is_empty():
            var has_due := false
            for k in b.cargo:
                if b.cargo[k].state == "transit" and b.cargo[k].edge_eta == m.w.day + 1:
                    has_due = true
                    break
            if has_due:
                var saved_day: int = m.w.day
                m.w.day += 1
                var before_d := _snap(m)
                for f in ["finance", "receipt", "forecast", "goods"]:
                    assert(not b.process(m, true, f))
                    assert(_snap(m) == before_d, "partial update on delivery fault: " + f)
                m.w.day = saved_day
                saw_deliver_fault = true

    # Mutating city rank in F1 must not alter F1 road coefficients during shipment fault recovery!
    if expect_road10:
        m.w.cities["RE0002"].rank = 9
        m.w.cities["RE0010"].rank = 9

    var before_s := _snap(m)
    for f in ["finance", "receipt", "forecast", "goods"]:
        assert(not b.process(m, false, f))
        assert(_snap(m) == before_s, "partial update on ship fault: " + f)
    saw_ship_fault = true
    assert(b.process(m, false))
    if expect_road10:
        assert(b.roads["RT01"].rank2 == 2 * int(m.road_levels["RT01"]))
        assert(b.roads["RT11"].rank2 == 2 * int(m.road_levels["RT11"]))
    var after_s := _snap(m)
    assert(not b.process(m, false))
    assert(_snap(m) == after_s)
    saw_dup_guard = true

    if trace_file != null:
        trace_file.close()
    assert(saw_deliver_fault and saw_ship_fault and saw_dup_guard)
    assert(not m.w.save_to_slot(1) and m.w.get_slot_summary(1).status == "unsupported")
    var label := "city_rank"
    if expect_road10:
        label = "road10"
    print("5f1 FAULT PASS ", label)
    scene.free()
    quit()
