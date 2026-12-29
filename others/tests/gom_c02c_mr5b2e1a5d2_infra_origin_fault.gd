extends "res://others/tests/gom_c02c_mr5b2e1a5a_infra_transport.gd"


func origin_snapshot(m) -> PackedByteArray:
    var b = m.background
    return var_to_bytes([
        m.w.stock, m.w.price, m.w._market_trial_funds(), m.core._purpose_book,
        m.core._purpose.rows, m.core._regional_offers, b.cargo, b.ticks,
        b.origin_ledger, b.ages, b.shipment, b.arrival, b.last_day, m.serial,
    ])


func run() -> void:
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    if OS.get_cmdline_user_args().has("--expect-reject"):
        assert(scene.startup_error == "invalid infrastructure configuration" and scene.market == null)
        scene.free()
        print("5d2 REJECT PASS")
        quit()
        return
    var m = scene.market
    var b = m.background
    assert(b is Infra and b.origin_mode and b.unit_ticks == 16 and b.preserve)
    assert(b.queue_mode in ["i6", "i7", "i8"])
    for i in 4:
        assert(m.advance(true, "", true).ok)
        assert(b.shipment.get("origin_unit") == "16ticks")
        assert(b.shipment.get("ticks") == {})
        assert(b.shipment.has("origin_ticks") and b.shipment.has("blocked_edges"))
        for okey in b.shipment.origin_ticks:
            var rec: Dictionary = b.shipment.origin_ticks[okey]
            assert(rec.prev + rec.added - rec.overflow - rec.used == rec.closing)
            assert(rec.closing >= 0)
    var before := origin_snapshot(m)
    # Fault injection: finance / receipt / forecast / goods -> ZERO partial update!
    for fault in ["finance", "receipt", "forecast", "goods"]:
        assert(not b.process(m, false, fault))
        assert(before == origin_snapshot(m))
    # Mutated origin src on pending cargo -> rejected with ZERO partial update!
    if not b.cargo.is_empty():
        var first_key: String = b.cargo.keys()[0]
        var orig_src: String = b.cargo[first_key].src
        b.cargo[first_key].src = "RE9999"
        var bad_snap := origin_snapshot(m)
        assert(not b.process(m, false))
        assert(bad_snap == origin_snapshot(m))
        b.cargo[first_key].src = orig_src
    # Reservation mismatch on real cargo -> rejected with ZERO partial update!
    if not b.cargo.is_empty():
        var rkey: String = b.cargo.keys()[0]
        var orig_eta: int = m.core._purpose_book.reservations[rkey].eta
        m.core._purpose_book.reservations[rkey].eta = orig_eta + 5
        var res_snap := origin_snapshot(m)
        assert(not b.process(m, false))
        assert(res_snap == origin_snapshot(m))
        m.core._purpose_book.reservations[rkey].eta = orig_eta
    assert(m.valid_funds(m.w._market_trial_funds()))
    assert(not m.w.save_to_slot(1) and m.w.get_slot_summary(1).status == "unsupported")
    # Confirm normal commit still succeeds and origin_ledger advances cleanly
    assert(b.process(m, false))
    assert(b.shipment.get("origin_unit") == "16ticks")
    scene.free()
    print("5d2 FAULT PASS ", b.queue_mode)
    quit()
