extends "res://others/tests/gom_c02c_d1_market_run.gd"

const Offers := preload("res://scripts/regional_price_offers.gd")
const Orders := preload("res://scripts/purpose_orders.gd")
const PROFILE := {"start_day": START, "price_policy": "local_v1", "market_reconstruction_mode": "regional_price_v1"}


func run() -> void:
    assert(OS.has_environment("XDG_DATA_HOME"))
    seed(40401)
    _settings()
    _offers()
    _world()
    print("MR-3 A01/A04/A05 regional candidate OK")
    quit()


func _settings() -> void:
    var detached := WorldScript.new()
    assert(not detached.select_economy_profile("economy_v1", PROFILE).ok)
    detached.finance_mode = "finite"
    for edit in [{"market_reconstruction_mode": 5}, {"price_policy": "fixed"},
            {"land_policy": "direct_v1"}, {"arrival_policy": "legacy_total"}]:
        assert(not detached.select_economy_profile("economy_v1", PROFILE.merged(edit, true)).ok, str(edit))
    detached.free()


func _offers() -> void:
    for sample in [[10.0, 0.0], [15.0, 0.075], [20.0, 0.15], [30.0, 0.15]]:
        assert(is_equal_approx(Offers.discount(sample[0], 2.0, 5), sample[1]))
    assert(Offers.discount(10, 0, 5) == 0.0)
    assert(Offers.urgency(0, 2) == 0.0 and Offers.urgency(1, 4) == 0.25)
    assert(Offers.urgency(4, 4) == 1.0 and Offers.urgency(0, 0) == 0.0)
    var orders := {
        "a": {"side": "buy", "payer": ["city_private", "X", ""], "city": "X", "open_qty": 3, "price": 70},
        "b": {"side": "buy", "payer": ["city_private", "X", ""], "city": "X", "open_qty": 3, "price": 70},
        "c": {"side": "buy", "payer": ["city_public", "X", "funds"], "city": "X", "open_qty": 2, "price": 40}}
    var bids := {"a": {"price": 100.0}, "b": {"price": 110.0}, "c": {"price": 50.0}}
    var funds := {"private": {"X": 500.0}, "public": {"X": 80.0}}
    var budget := Orders.budget_diagnostics(orders, funds, bids)
    assert(budget.accounts["city_private/X/"].wanted == 630.0)
    assert(budget.accounts["city_private/X/"].shortfall == 130.0 and budget.accounts["city_public/X/funds"].shortfall == 20.0)
    assert(budget.orders == {"a": 3, "b": 3, "c": 1})


func _world() -> void:
    var w := make_world(PROFILE)
    var old := make_world(PROFILE.merged({"market_reconstruction_mode": "purpose_orders_v1"}, true))
    var checkpoint := w.make_market_trial_checkpoint()
    assert(w.get_market_trial_price_parameters().policy == PROFILE.market_reconstruction_mode)
    assert(checkpoint.stock == old.stock and checkpoint.funds == old._market_trial_funds())
    assert(w.price.RE0003.PR003 > old.price.RE0003.PR003 and w.get_ask_price("RE0003", "PR003") == 0.0)
    assert(not w.select_economy_profile("economy_v1", PROFILE).ok)
    assert(not w.player_buy("PR003", 1) and not w.player_move("RE0002"))
    assert(not w.prepare_market_trial_day(START + 1, {"RE0003": {"PR003": 1.0}}).ok)
    var refs := w.get_market_trial_regional_structure()
    var missed := 0
    for city in refs:
        for pid in refs[city]:
            if not w.stock[city].has(pid):
                missed += 1
                assert(not w.price[city].has(pid) and not w.get_market_trial_price_info(city, pid).registered)
    assert(missed > 0)
    var materials := w.get_market_trial_regional_margins()
    var salted: Dictionary = materials["RE0003:SALT_FISH:1"]
    assert(salted.material_margin < 0.0 and is_equal_approx(salted.material_ratio, 30.198967795210564 / 26.0))
    assert(salted.nominal_output > 0.0 and materials.size() == 90)

    seed(711)
    var expected := randi()
    seed(711)
    var notices := []
    w.world_updated.connect(func(): notices.append(w.day))
    for failure in ["production", "household", "service", "price", "purpose", "orders", "offer", "commit"]:
        var result := w.step_market_trial_day(START + 1, {}, false, failure)
        assert(not result.ok and result.error.begins_with("injected"), str([failure, result]))
        assert(w.make_market_trial_checkpoint() == checkpoint)
    assert(notices.is_empty() and randi() == expected)
    var daily := w.step_market_trial_day(START + 1)
    assert(daily.ok, str(daily.get("error")))
    assert(notices == [START + 1] and w.get_market_trial_regional_structure() == refs)
    var baseline := old.step_market_trial_day(START + 1)
    assert(baseline.ok and daily.household.desired_quantities != baseline.household.desired_quantities)
    var quotes := w.get_market_trial_regional_offers()
    var book := w.get_market_purpose_orders()
    assert(not quotes.is_empty() and quotes.keys().size() == book.open.keys().size())
    for key in quotes:
        var order: Dictionary = book.open[key]
        var offer: Dictionary = quotes[key]
        assert(offer.day == START + 1 and offer.order_id == order.id and offer.quantity == order.open_qty)
        if order.side == "buy":
            var forecast: Dictionary = daily.purpose_orders.buy[key].forecast
            assert(offer.lead_requested == forecast.lead_requested and offer.lead_deficit == forecast.lead_deficit)
            assert(is_equal_approx(offer.price, order.price * (1.0 + 0.1 * offer.urgency)))
        else:
            assert(offer.price <= order.price)
    assert(w._market_trial_funds() == checkpoint.funds)
    old.free()
    w.free()
