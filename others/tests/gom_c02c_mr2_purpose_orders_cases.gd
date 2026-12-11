extends "res://others/tests/gom_c02c_d1_market_run.gd"

const Demand = preload("res://scripts/purpose_order_demand.gd")
const Forecast = preload("res://scripts/purpose_order_forecast.gd")
const Book = preload("res://scripts/purpose_order_book.gd")
const Orders = preload("res://scripts/purpose_orders.gd")
const PROFILE := {"start_day": START, "price_policy": "local_v1", "market_reconstruction_mode": Demand.MODE}


func run() -> void:
    var world := make_world(PROFILE)
    var core = world._market_trial
    var plan := Demand.new(core.get_catalog().products, core.get_nominal())
    var before := world.make_market_trial_checkpoint_json()
    var view := plan.snapshot(START, core._production, core._household, core._services,
        world.price, core._purpose, 90)
    assert(view.ok, str(view))
    assert(not view.demand.RE0001.PR003.is_empty() and core._purpose.priority.size() == 82)
    assert(view.demand.RE0001.PR003.has("household"))
    assert(Demand.account("RE0001", "public") == ["city_public", "RE0001", "funds"])
    assert(Demand.account("RE0001", "industry:X") == ["city_private", "RE0001", ""])
    assert(plan.window("PR005") == 2 and plan.window("PR003") == 10)
    assert(Demand.suppression(0, 2, 5) == 1.0 and Demand.suppression(10, 2, 5) == 1.0)
    assert(Demand.suppression(15, 2, 5) == 0.5 and Demand.suppression(20, 2, 5) == 0.0)
    assert(Demand.suppression(21, 2, 5) == 0.0 and Demand.suppression(100, 0, 5) == 1.0)
    assert(not world.player_buy("PR003", 1) and not world.player_move("RE0002"))
    assert(not world.prepare_market_trial_day(120, {"RE0001": {"PR003": 1.0}}).ok)
    var fixture: Demand.Stock = core._purpose.fork()
    var rate: float = core.get_nominal().RE0005.PR024.s
    var target := plan.window("PR024")
    var product: Dictionary = fixture.rows.RE0005.PR024
    product.free = 2.0 * target * rate + 0.125
    product.protected = 0.125
    var reduced := plan.snapshot(START, core._production, core._household, core._services,
        world.price, fixture, 90)
    var key := "RE0005:SMOKE:1"
    assert(reduced.ok and reduced.suppression[key].factor == 0.0)
    assert(reduced.suppression[key].inputs.PR023.planned == 0.0)
    assert(is_equal_approx(reduced.suppression[key].inputs.PR023.nominal, 1.95))
    var keep := reduced.demand.RE0005.PR006["industry:RE0005:SMOKE"] as Array
    assert(keep.any(func(line): return line.reason == "processing" and line.nominal > 0.0 and line.qty == 0.0))
    assert(world.make_market_trial_checkpoint_json() == before)
    print("MR-2 U1 demand, periods, account and suppression OK")
    forecast_cases()
    book_cases(world)
    world.free()
    atomic_cases()
    quit()

func forecast_cases() -> void:
    var lifestyle := {"household": [{"stage": 3, "offset": 0, "nominal": 0.8, "qty": 0.8, "reason": "household"}]}
    var result := Forecast.project(lifestyle, "H", {"assigned": {"household": 1.0}}, [0.2, 0.2],
        [], 119, 3, 5, false, {})
    assert(absf(result.household.raw - 3.8) <= 1e-9 and result.household.qty == 3)
    var competing := {"household": [{"stage": 3, "offset": 1, "nominal": 8.0, "qty": 8.0, "reason": "household"}],
        "industry:salt": [{"stage": 2, "offset": 1, "nominal": 6.0, "qty": 6.0, "reason": "processing"}]}
    var salt := Forecast.project(competing, "HI", {}, [10.0, 0.0], [], 119, 1, 1, true, {})
    assert(salt.household.local == 8.0 and salt["industry:salt"].local == 2.0)
    assert(salt.household.qty == 0 and salt["industry:salt"].qty == 4)
    var received := Forecast.project(lifestyle, "H", {}, [0.0, 0.0],
        [{"eta": 120, "purpose": "household", "remaining": 2}], 119, 1, 2, true, {})
    assert(received.household.lead_deficit == 0.8 and absf(received.household.arrivals - 1.6) <= 1e-9)
    var ending := Forecast.project(lifestyle, "H", {}, [0.0, 0.0], [
        {"eta": 122, "purpose": "household", "remaining": 2},
        {"eta": 123, "purpose": "household", "remaining": 3},
        {"eta": 118, "purpose": "household", "remaining": 4},
        {"eta": null, "purpose": "household", "remaining": 5}], 119, 1, 2, true, {})
    assert(ending.household.eta == {"valid": 5, "late": 4, "outside": 3, "unknown": 5})
    assert(ending.household.arrivals == 0.0 and ending.household.end_owned == 2.0)
    assert(absf(ending.household.raw - 0.4) <= 1e-9 and ending.household.lead_deficit == 0.8)
    var slow := {"public": [{"stage": 4, "offset": 0, "nominal": 0.02, "qty": 0.02, "reason": "service"}]}
    assert(Forecast.project(slow, "P", {}, [0.0, 0.0], [], 119, 5, 21, false, {}).public.small_lot)
    assert(not Forecast.project(slow, "P", {}, [0.0, 0.0], [], 119, 5, 21, true, {}).public.small_lot)
    var pending := [{"eta": 175, "purpose": "public", "remaining": 1}]
    var smaller := Forecast.project(slow, "P", {}, [0.0, 0.0], pending, 119, 5, 21, false, {})
    assert(smaller.public.eta.outside == 1 and smaller.public.raw > 0 and smaller.public.qty == 0)
    var exactly := Forecast.project(lifestyle, "H", {"assigned": {"household": 2.4}}, [0.0, 0.0],
        [], 119, 3, 2, true, {})
    assert(exactly.household.lead_deficit < 1e-9 and exactly.household.lead_empty and exactly.household.qty == 1)

    var route := Forecast.new()
    assert(route.configure({"cities": {"a": {}, "b": {}, "c": {}, "d": {}}, "routes": [
        {"from": "a", "to": "b", "days": 2}, {"from": "b", "to": "c", "days": 3}]}))
    var sources := {"a": {"units": 9, "structural": true}, "c": {"units": 4, "structural": true},
        "d": {"units": 5, "structural": true}}
    var source := route.source_for("a", sources, 8, false)
    assert(source.city == "c" and source.lead == 6 and source.remote_units == 4 and source.blocked_units == 5)
    assert(route.source_for("a", sources, 31, false).kind == "unknown")
    print("MR-2 U2 allocation, dated receipts, restock, small lots and roads OK")

func book_cases(w: World) -> void:
    var core = w._market_trial
    var stock = core._purpose
    var before := w.make_market_trial_checkpoint_json()
    var address := Book.key("RE0001", "household", "PR003", "buy")
    var sell := Book.key("RE0001", "free", "PR003", "sell")
    var buy := {"city": "RE0001", "purpose": "household", "pid": "PR003", "side": "buy", "open_qty": 3,
        "payer": Demand.account("RE0001", "household")}
    var intents := {address: buy, sell: {"city": "RE0001", "purpose": "free", "pid": "PR003", "side": "sell", "open_qty": 1}}
    var result := Book.evaluate(Book.empty(118), 119, intents)
    var first := int(result.book.open[address].id)
    assert(result.book.open.size() == 2)
    assert(Book.evaluate(result.book, 119, intents).is_empty())
    buy.open_qty = 2
    var continuing := Book.evaluate(result.book, 120, intents)
    assert(continuing.book.open[address].id == first and continuing.events.any(func(e): return e.kind == "shrink"))
    var closed := Book.evaluate(continuing.book, 121, {})
    assert(closed.book.open.is_empty())
    var reissued := Book.evaluate(closed.book, 122, intents)
    assert(reissued.book.open[address].id > first)

    var routes := Forecast.new()
    assert(routes.configure({"cities": w.cities, "routes": w.routes}))
    assert(Book.reserve_candidate(continuing.book, address, "RE0004", 3, 121, 125, stock, routes, 3).is_empty())
    var accepted := Book.reserve_candidate(continuing.book, address, "RE0004", 2, 121, 125, stock, routes, 3)
    assert(not accepted.is_empty() and not accepted.open.has(address) and accepted.reservations["1"].remaining == 2)
    assert(Book.reserve_candidate(accepted, address, "RE0004", 1, 121, 125, stock, routes, 3).is_empty())
    assert(Book.release_candidate(accepted, "1", true).is_empty())
    var expired := accepted.duplicate(true)
    expired.day = 126
    assert(Book.release_candidate(expired, "1", true).reservations["1"].released == 2)

    assert(Book.deliver_candidate(accepted, "1", 3, stock).is_empty())
    var delivery := Book.deliver_candidate(accepted, "1", 2, stock)
    assert(not delivery.is_empty() and not delivery.registration_candidate)
    assert(delivery.stock.rows.RE0001.PR003.assigned.household == 2.0)
    assert(stock.rows.RE0004.PR003.free - delivery.stock.rows.RE0004.PR003.free == 2.0)
    assert(Book.deliver_candidate(delivery.book, "1", 1, delivery.stock).is_empty())
    var registration = stock.fork()
    registration.rows.RE0001.erase("PR003")
    assert(Book.deliver_candidate(accepted, "1", 2, registration).registration_candidate)
    assert(w.make_market_trial_checkpoint_json() == before)

    w.stock.RE0004.PR003.qty -= 2.0
    w.stock.RE0001.PR003.qty += 2.0
    core._purpose = delivery.stock
    var after := w.step_market_trial_day(120)
    assert(after.ok, str(after))
    assert(w.get_market_purpose_stock("RE0001", "PR003").assigned.household < 2.0)
    assert(w.get_market_purpose_stock("RE0001", "PR003").last_used.household == 120)
    print("MR-2 U3 lifecycle, reservation and physical delivery candidate OK")

func atomic_cases() -> void:
    var w := make_world(PROFILE)
    var old := make_world(PROFILE.merged({"market_reconstruction_mode": "purpose_stock_v1"}, true))
    var old_state := old.make_market_trial_checkpoint()
    var cp := w.make_market_trial_checkpoint()
    assert(cp.schema == 4 and cp.purpose_orders.day == START and not cp.purpose_orders.open.is_empty())
    assert(not w.restore_market_trial_checkpoint(old_state).ok and not old.restore_market_trial_checkpoint(cp).ok)
    var projected := cp.duplicate(true)
    projected.erase("purpose_orders")
    projected.erase("order_fingerprint")
    projected.schema = 3
    projected.market_reconstruction_mode = "purpose_stock_v1"
    assert(projected == old_state)
    var original := w.make_market_trial_checkpoint_json()
    assert(w.restore_market_trial_checkpoint_json(original).ok)
    assert(w.make_market_trial_checkpoint_json() == original)

    var sample := cp.purpose_orders.open.keys()[0] as String
    var read := w.get_market_purpose_orders()
    read.open.clear()
    assert(not w.get_market_purpose_orders().open.is_empty())
    for problem in ["id", "purpose", "payer", "open_qty", "reserved", "updated", "unexpected"]:
        var broken := cp.duplicate(true)
        broken.purpose_orders.open[sample][problem] = -1
        assert(not w.restore_market_trial_checkpoint(broken).ok, problem)
    var malformed := cp.duplicate(true)
    malformed.purpose_orders.reservations["1"] = {}
    assert(not w.restore_market_trial_checkpoint(malformed).ok)
    assert(w.make_market_trial_checkpoint_json() == original)
    seed(711)
    var expected := randi()
    seed(711)
    var notices := []
    w.world_updated.connect(func(): notices.append(w.day))
    for fail_at in ["production", "household", "service", "price", "purpose", "orders", "commit"]:
        assert(not w.step_market_trial_day(120, {}, false, fail_at).ok, fail_at)
        assert(w.make_market_trial_checkpoint_json() == original)
    var ticket := w.prepare_market_trial_day(120, {}, false)
    assert(ticket.ok, str(ticket))
    w._market_trial._purpose_book.next_order += 1
    assert(not w.commit_market_trial_day(ticket.ticket).ok)
    w._market_trial._purpose_book.next_order -= 1
    assert(w.make_market_trial_checkpoint_json() == original and notices.is_empty() and randi() == expected)
    var completed := w.step_market_trial_day(120)
    assert(completed.ok and completed.has("purpose_orders") and notices == [120], str(completed.get("error")))
    assert(not completed.purpose_orders.buy.is_empty() and not completed.purpose_orders.sell.is_empty())
    assert(w.get_market_purpose_orders().day == 120 and not w.commit_market_trial_day(ticket.ticket).ok)

    var budget := Orders.budget_diagnostics({
        "one": {"side": "buy", "payer": Demand.account("X", "household"), "city": "X", "open_qty": 3, "price": 100},
        "two": {"side": "buy", "payer": Demand.account("X", "business"), "city": "X", "open_qty": 3, "price": 110},
        "three": {"side": "buy", "payer": Demand.account("X", "public"), "city": "X", "open_qty": 1, "price": 50}},
        {"private": {"X": 500}, "public": {"X": 80}})
    assert(budget.accounts["city_private/X/"].wanted == 630.0)
    assert(budget.accounts["city_private/X/"].shortfall == 130.0 and budget.accounts["city_public/X/funds"].shortfall == 0.0)
    assert(budget.orders == {"one": 3, "two": 3, "three": 1})
    print("MR-2 U4 atomic state, strict restore and shared budget OK")
    old.free()
    w.free()
