extends "res://others/tests/gom_c02c_mr3_regional_price_cases.gd"


func run() -> void:
    var opts := PROFILE.merged({"market_reconstruction_mode": "local_supply_v1"}, true)
    var bare := WorldScript.new()
    assert(not bare.select_economy_profile("economy_v1", opts).ok)
    bare.finance_mode = "finite"
    for edit in [{"market_reconstruction_mode": 1}, {"market_reconstruction_mode": "unknown"},
            {"land_policy": "direct_v1"}, {"price_policy": "fixed"}, {"arrival_policy": "legacy_total"}]:
        assert(not bare.select_economy_profile("economy_v1", opts.merged(edit, true)).ok)
    bare.free()
    var w := make_world(opts)
    var old := make_world(PROFILE)
    var start := w.make_market_trial_checkpoint()
    assert(start.schema == 6 and old.price == w.price and old.stock == w.stock)
    assert(old._market_trial_funds() == w._market_trial_funds())
    assert(not w.player_buy("PR003", 1) and not w.player_move("RE0002"))
    assert(not w.prepare_market_trial_day(120, {"RE0003": {"PR003": 1}}).ok)
    assert(not old.restore_market_trial_checkpoint(start).ok)
    assert(not w.restore_market_trial_checkpoint(old.make_market_trial_checkpoint()).ok)
    old.free()
    var notices := []
    w.world_updated.connect(func(): notices.append(w.day))
    seed(40401)
    var expected := randi()
    seed(40401)
    for failure in ["forecast", "external", "orders", "offer", "commit"]:
        assert(not w.step_market_trial_day(120, {}, false, failure).ok)
        assert(w.make_market_trial_checkpoint() == start)
    var before := w.prepare_market_trial_day(120, {}, false)
    var next := w.prepare_market_trial_day(120, {}, false)
    assert(before.ok and next.ok and not w.commit_market_trial_day(before.ticket).ok)
    assert(w.make_market_trial_checkpoint() == start and notices.is_empty() and expected == randi())
    assert(w.commit_market_trial_day(next.ticket).ok and not w.commit_market_trial_day(next.ticket).ok)
    var saved := w.make_market_trial_checkpoint()
    var valid := w.restore_market_trial_checkpoint_json(w.make_market_trial_checkpoint_json())
    assert(valid.ok, str(valid))
    for field in ["schema", "local_fingerprint", "external", "day", "offer", "sell", "purpose"]:
        var bad := saved.duplicate(true)
        var key: String = bad.regional_state.offers.keys()[0]
        match field:
            "external": bad.regional_state.external.protection.RE0003.PR003 = 10000
            "day": bad.regional_state.external.day += 1
            "offer": bad.regional_state.offers[key].quantity += 1
            "purpose": bad.purpose_orders.open[key].purpose = "broken"
            "sell":
                for address in bad.purpose_orders.open:
                    if address.ends_with("/sell"):
                        bad.purpose_orders.open[address].open_qty += 1
                        break
            _: bad[field] = -1
        assert(not w.restore_market_trial_checkpoint(bad).ok, field)
        assert(w.make_market_trial_checkpoint() == saved)
    for city in w.stock:
        for pid in w.stock[city]:
            var view := w.get_market_external_stock(city, pid)
            assert(view.purchase_limit <= w.get_market_purpose_stock(city, pid).purchase_limit)
            assert(view.purchase_limit == saved.purpose_orders.open.get(city + "/free/" + pid + "/sell", {}).get("open_qty", 0))
    w.free()
    print("MR3a isolation and save OK")
    quit()
