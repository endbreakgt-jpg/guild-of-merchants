extends "res://others/tests/gom_c02c_mr3_regional_price_cases.gd"


func run() -> void:
    assert(OS.has_environment("XDG_DATA_HOME"))
    seed(40401)
    var w := make_world(PROFILE)
    var old := make_world(PROFILE.merged({"market_reconstruction_mode": "purpose_orders_v1"}, true))
    var start := w.make_market_trial_checkpoint()
    assert(start.schema == 5 and start.regional_state.history.segments[0].day == START)
    assert(not old.restore_market_trial_checkpoint(start).ok)
    assert(not w.restore_market_trial_checkpoint(old.make_market_trial_checkpoint()).ok)
    assert(not old.prepare_market_trial_day(START + 1, {}, false, "", []).ok)
    old.free()
    var opening_projection: Dictionary = w._market_trial._household.get_price_projection(w._market_trial._regional_reference)
    var closure := ["RT01", "RT02", "RT03", "RT04"]
    assert(not w.prepare_market_trial_day(START + 1, {}, false, "", ["invalid"]).ok)
    assert(not w.prepare_market_trial_day(START + 1, {}, false, "", ["RT01", "RT01"]).ok)
    assert(not w.prepare_market_trial_day(START + 1, {}, false, "offer", closure).ok)
    assert(w.make_market_trial_checkpoint() == start)
    var stale := w.prepare_market_trial_day(START + 1, {}, false)
    var staged := w.prepare_market_trial_day(START + 1, {}, true, "", closure)
    assert(stale.ok and staged.ok and not w.commit_market_trial_day(stale.ticket).ok)
    assert(w.make_market_trial_checkpoint() == start)
    var adopted := w.commit_market_trial_day(staged.ticket)
    assert(adopted.ok and not w.commit_market_trial_day(staged.ticket).ok)
    assert(adopted.household.desired_quantities == opening_projection.quantities)
    assert(adopted.regional_structure != start.price_fingerprint)
    var ended := w.make_market_trial_checkpoint()
    assert(ended.regional_state.history.segments.size() == 2)
    assert(w.price != start.price)
    var raw := w.make_market_trial_checkpoint_json()
    var read := w.get_market_trial_regional_offers()
    read.clear()
    assert(w.make_market_trial_checkpoint_json() == raw)
    var restored := w.restore_market_trial_checkpoint_json(raw)
    assert(restored.ok, str(restored))
    assert(w.make_market_trial_checkpoint_json() == raw)
    var address: String = ended.regional_state.offers.keys()[0]
    for field in ["order_id", "day", "quantity", "price", "reference_fallback", "payer"]:
        var corrupted := ended.duplicate(true)
        corrupted.regional_state.offers[address][field] = -1
        assert(not w.restore_market_trial_checkpoint(corrupted).ok, field)
    var corrupted := ended.duplicate(true)
    corrupted.regional_state.history.segments[0].day += 1
    assert(not w.restore_market_trial_checkpoint(corrupted).ok)
    corrupted = ended.duplicate(true)
    corrupted.regional_state.history.segments[1].structure = "broken"
    assert(not w.restore_market_trial_checkpoint(corrupted).ok)
    corrupted = ended.duplicate(true)
    corrupted.price.RE0003.PR003 = INF
    assert(not w.restore_market_trial_checkpoint(corrupted).ok)
    assert(w.make_market_trial_checkpoint_json() == raw)
    var replay := w.prepare_market_trial_day(START + 2, {}, false, "", [])
    assert(replay.ok and w.commit_market_trial_day(replay.ticket).ok and w.price == start.price)
    var history := w.get_market_trial_price_history("RE0003", "PR003")
    assert(history.size() == 3 and history[str(START)] == history[str(START + 2)])
    assert(history[str(START + 1)] != history[str(START)])
    for pid in w.products:
        if not w.stock.RE0003.has(pid):
            assert(w.get_market_trial_price_history("RE0003", pid).is_empty())

    # Exercise rollover by preparing a future history candidate directly.
    var horizon := START + 65
    var future: Dictionary = w._market_trial._prepare_regional_revision(horizon, null)
    assert(future.history.segments.size() == 1 and future.history.segments[0].day == horizon - 59)
    assert(not w._market_trial._restore_regional(future.history, horizon, w.price, w.stock).is_empty())
    var invalid_history: Dictionary = future.history.duplicate(true)
    invalid_history.segments[0].day -= 1
    assert(w._market_trial._restore_regional(invalid_history, horizon, w.price, w.stock).is_empty())
    w.free()
    print("MR-3 A05/A06 regional revision, checkpoint and history OK")
    quit()
