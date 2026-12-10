extends SceneTree

const PurposeStock = preload("res://scripts/purpose_stock.gd")
const PROFILE := {"start_day": 119, "price_policy": "local_v1",
    "market_reconstruction_mode": PurposeStock.MODE}


func _initialize() -> void:
    call_deferred("_run")


func world(mode: bool = true) -> World:
    var w := World.new()
    w.finance_mode = "finite"
    w.external_trade_mode = "off"
    var options := PROFILE.duplicate()
    if not mode:
        options.erase("market_reconstruction_mode")
    var result := w.select_economy_profile("economy_v1", options)
    assert(result.ok, str(result))
    root.add_child(w)
    assert(w.economy_profile_status().ok, str(w.economy_profile_status()))
    return w


func _run() -> void:
    var old := world(false)
    var isolated := world()
    var purpose: PurposeStock = isolated._market_trial._purpose
    assert(isolated.stock == old.stock and isolated.price == old.price)
    assert(isolated._market_trial_funds() == old._market_trial_funds())
    assert(purpose.priority.size() == 82 and not purpose.priority.has("PR081"))
    var multiple := 0
    for ranks in purpose.priority.values():
        multiple += int(ranks.length() > 1)
    assert(multiple == 24)
    var catalog := isolated._market_trial.get_catalog()
    var source := FileAccess.get_file_as_string(PurposeStock.PRIORITY_PATH).strip_edges()
    for damaged in [source + "\nPR003,IH", source.replace("PR003,IH", "PR003,HH"),
            source.replace("PR003,IH\n", ""), source + "\nPR081,H", source + "\nPR999,P"]:
        assert(PurposeStock.read_priority(damaged, catalog.products).is_empty())
    var totals := {}
    for city in isolated.stock:
        totals[city] = {}
        for pid in isolated.stock[city]:
            totals[city][pid] = isolated.stock[city][pid].qty
            var v := purpose.view(city, pid)
            assert(v.registered and v.free == totals[city][pid] and v.assigned.is_empty())
    assert(purpose.valid(totals) and not purpose.view("RE0001", "PR081").circulating)
    assert(isolated.traders.is_empty() and isolated.water_routes.is_empty() and isolated._player_contracts == null)
    assert(not isolated.enable_water_logistics and not isolated.enable_travel_events and not isolated.enable_player_decay)
    assert(not isolated.select_economy_profile("economy_v1", PROFILE).ok)
    assert(not isolated.player_buy("PR003", 1) and not isolated.player_sell("PR003", 1))
    assert(not isolated.player_move("RE0002") and not isolated.consign("RE0001", "PR003", 1))
    assert(not isolated.contracts_can_accept() and not isolated.debug_test_inventory_begin())
    assert(isolated.warehouse_deposit(["player", "YOU", ""], "RE0001", "PR003", 1, 1) == -1)
    isolated.step_one_day()
    isolated.finalize_day()
    isolated._add_stock_inflow("RE0001", "PR003", 1)
    assert(isolated.day == 119 and isolated.stock == old.stock and purpose.valid(totals))

    var fixture := purpose.fork() as PurposeStock
    var row: Dictionary = fixture.rows.RE0001.PR003
    row.free -= 0.75
    row.assigned.household = 0.75
    assert(fixture.valid(totals) and fixture.view("RE0001", "PR003").assigned.household == 0.75)
    assert(purpose.rows.RE0001.PR003.assigned.is_empty())
    row.protected = row.free + 1.0
    assert(not fixture.valid(totals))
    row.protected = 0.0
    row.assigned.invalid = 0.0
    assert(not fixture.valid(totals))
    row.assigned.erase("invalid")
    row.free += 1.0
    assert(not fixture.valid(totals))
    for invalid in [-1.0, INF, NAN]:
        row.free = invalid
        assert(not fixture.valid(totals))
    row.free = totals.RE0001.PR003 - 0.75
    row.handoff = 0.75
    assert(not fixture.valid(totals))
    row.handoff = 0.0
    assert(fixture.valid(totals))
    var zero := false
    for city in totals:
        for pid in totals[city]:
            if totals[city][pid] == 0.0:
                zero = true
                assert(fixture.view(city, pid).registered and fixture.view(city, pid).purchase_limit == 0)
    assert(zero and not fixture.view("RE0001", "PR081").registered)
    _allocation_cases()
    _protection_calendar(isolated)
    _core_cases(isolated)
    _atomic_cases(isolated, old)
    print("MR-1 U1 category, isolation and allocation validation OK")
    old.free()
    isolated.free()
    quit()

func _allocation_cases() -> void:
    var p := PurposeStock.new()
    p.priority = {"fish": "HI", "wheat": "IH", "board": "PI", "paper": "PIH"}
    p.placements = {"a": "town", "b": "town"}
    p.placement_inputs = {"a": p.priority, "b": p.priority}
    p.rows = {"town": {}}
    for pid in p.priority:
        p.rows.town[pid] = {"free": 6.0, "assigned": {}, "last_used": {}, "protected": 0.0, "handoff": 0.0}
    var claims := []
    for pid in p.priority:
        claims.append(p.claim(0, "town", pid, "industry:a", 6.0))
        claims.append(p.claim(0, "town", pid, "industry:b", 3.0))
        if p.priority[pid].contains("H"):
            claims.append(p.claim(3, "town", pid, "household", 6.0))
        if p.priority[pid].contains("P"):
            claims.append(p.claim(4, "town", pid, "public", 6.0))
    assert(p.allocate(claims, 0))
    for pid in ["fish", "board", "paper"]:
        assert(p.available("town", pid, "industry:a") == 0.0)
    assert(p.available("town", "wheat", "industry:a") == 4.0)
    assert(p.available("town", "wheat", "industry:b") == 2.0)
    assert(p.allocate(claims, 3))
    assert(p.available("town", "fish", "household") == 6.0)
    assert(p.available("town", "wheat", "household") == 6.0)
    assert(p.available("town", "paper", "household", true) == 0.0)

    var fish: Dictionary = p.rows.town.fish
    fish.free = 30.0
    var after := p.claim(3, "town", "fish", "household", 10.0)
    var before := p.claim(0, "town", "fish", "industry:a", 4.0)
    assert(p.protect([after], {"town": {"fish": 15.0}}, true).town.fish.required == 0.0)
    assert(p.protect([before, after], {"town": {"fish": 15.0}}, true).town.fish.prefix == [4.0, 4.0, 4.0, 4.0, 4.0])
    assert(p.view("town", "fish").purchase_limit == 26)
    assert(p.protect([after], {}, true).town.fish.required == 10.0)
    fish.assigned.household = 6.0
    fish.assigned["industry:b"] = 1.25
    assert(p.protect([after], {}, true).town.fish.required == 4.0)
    assert(p.allocate([after], 3))
    assert(p.use("town", "fish", "household", 7.5, 120, true))
    assert(fish.assigned.household == 0.0 and fish.assigned["industry:b"] == 1.25)
    assert(fish.last_used.household == 120 and fish.free == 28.5)
    var multi := p.protect([before, after], {"town": {"fish": 6.0}}, true)
    assert(multi.town.fish.required == 8.0 and multi.town.fish.without_supply == 14.0)
    fish.free = 0.25
    p.protect([after], {}, true)
    assert(fish.protected == 0.25 and p.view("town", "fish").purchase_limit == 0)
    print("MR-1 U2 priority, proportional allocation, assigned-first, prefix protection OK")

func _core_cases(w: World) -> void:
    var notices := []
    w.world_updated.connect(func(): notices.append(w.day))
    assert(not w._external_transfer("RE0001", "PR003", "import", 10, 1.0, "test", "test"))
    assert(not w.step_market_trial_day(120, {"RE0001": {"PR003": 1.0}}).ok)
    assert(w.day == 119 and notices.is_empty())
    var ledger: PurposeStock = w._market_trial._purpose
    var smoke := "industry:RE0005:SMOKE"
    assert(ledger.eligible("RE0005", "PR023", smoke))
    assert(not ledger.eligible("RE0005", "PR003", smoke))
    for sample in [["PR023", 15.0], ["PR006", 0.125]]:
        var pid: String = sample[0]
        var amount: float = sample[1]
        w.stock.RE0005[pid].qty = amount
        ledger.rows.RE0005[pid].free = 0.0
        ledger.rows.RE0005[pid].protected = 0.0
        ledger.rows.RE0005[pid].assigned[smoke] = amount
    var opening := w.stock.duplicate(true)
    var prepared := w.prepare_market_trial_day(120)
    assert(prepared.ok, str(prepared))
    assert(opening == w.stock and notices.is_empty())
    var result := w.commit_market_trial_day(prepared.ticket)
    assert(result.ok and notices == [120] and w.day == 120, str(result.get("error")))
    assert(not w.commit_market_trial_day(prepared.ticket).ok)
    assert(result.purpose.balances == w._market_trial._purpose.observed_balances())
    var recipe: Dictionary = result.industry.recipes["RE0005:SMOKE:1"]
    assert(is_equal_approx(recipe.output, 0.5) and recipe.inputs.PR023.used == recipe.output * 1.5)
    assert(recipe.inputs.PR006.used == recipe.output * 0.25)
    assert(is_equal_approx(result.purpose.balances.RE0005.PR023.assigned[smoke], 15.0 - recipe.inputs.PR023.used))
    assert(is_equal_approx(result.purpose.balances.RE0005.PR006.assigned[smoke], 0.125 - recipe.inputs.PR006.used))
    var flow_count := 0
    for city in result.flows:
        for pid in result.flows[city]:
            var row: Dictionary = result.flows[city][pid]
            assert(absf(row.closing - w.stock[city][pid].qty) < 1e-9)
            flow_count += int(row.processing_output > 0.0)
    assert(flow_count > 0)
    print("MR-1 U3 city flows, production and atomic core commit OK")

func _atomic_cases(w: World, old: World) -> void:
    var original := w.make_market_trial_checkpoint_json()
    var cp := w.make_market_trial_checkpoint()
    assert(cp.schema == 3 and cp.purpose_state.day == 120)
    assert(old.make_market_trial_checkpoint().schema == 2)
    assert(not w.restore_market_trial_checkpoint(old.make_market_trial_checkpoint()).ok)
    assert(not old.restore_market_trial_checkpoint(cp).ok)
    assert(not w.restore_market_trial_checkpoint_json("{\"schema\":3," + original.substr(1)).ok)
    var copy := w.get_market_purpose_stock("RE0005", "PR023")
    copy.assigned.clear()
    assert(not w.get_market_purpose_stock("RE0005", "PR023").assigned.is_empty())

    seed(1837)
    var expected := randi()
    seed(1837)
    var hits := []
    w.world_updated.connect(func(): hits.append(w.day))
    for kind in ["production", "household", "service", "price", "purpose", "commit"]:
        assert(not w.step_market_trial_day(121, {}, false, kind).ok)
        assert(w.make_market_trial_checkpoint_json() == original)
    var stale := w.prepare_market_trial_day(121)
    assert(stale.ok, str(stale))
    var live: Dictionary = w._market_trial._purpose.rows.RE0005.PR023
    live.last_used["industry:RE0005:SMOKE"] = 121
    assert(not w.commit_market_trial_day(stale.ticket).ok)
    live.last_used["industry:RE0005:SMOKE"] = 120
    assert(w.make_market_trial_checkpoint_json() == original)
    for field in ["fingerprint", "date", "overprotect", "total", "purpose", "last_used", "funds"]:
        var broken := cp.duplicate(true)
        var row: Dictionary = broken.purpose_state.rows.RE0005.PR023
        match field:
            "fingerprint":
                broken.purpose_fingerprint = "incorrect"
            "date":
                broken.purpose_state.day += 1
            "overprotect":
                row.protected = row.free + 0.1
            "total":
                row.free += 0.1
            "purpose":
                row.assigned["industry:missing"] = 0.0
            "last_used":
                row.last_used["industry:RE0005:SMOKE"] = 121
            "funds":
                broken.funds.player += 1
        assert(not w.restore_market_trial_checkpoint(broken).ok, field)
        assert(w.make_market_trial_checkpoint_json() == original)
    assert(randi() == expected and hits.is_empty())
    var restored := world()
    assert(restored.restore_market_trial_checkpoint_json(original).ok)
    assert(restored.make_market_trial_checkpoint_json() == original)
    for day in range(121, 124):
        var detail := w.step_market_trial_day(day)
        var quiet := restored.step_market_trial_day(day, {}, false)
        assert(detail.ok and quiet.ok and detail.has("purpose") and not quiet.has("purpose"))
        assert(w.make_market_trial_checkpoint_json() == restored.make_market_trial_checkpoint_json())
    assert(hits == [121, 122, 123])
    restored.free()
    print("MR-1 U4 failure, stale ticket, restore, state and detail gate OK")


func _protection_calendar(w: World) -> void:
    var b: ProductionSystem = w._market_trial._production
    var expected: Dictionary = b.snapshot()
    var day := 120
    var due := 0
    var later := 0
    var claims := b.purpose_claims(day)
    for id in b._model.maintenance:
        var rule: Dictionary = b._model.maintenance[id]
        var stored: Dictionary = expected.maintenance[id]
        assert(not stored.cycle_started)
        var matching := claims.filter(func(row):
            return row.stage == 0 and row.city == rule.city_id and row.pid == rule.product_id \
                and row.purpose == "industry:" + rule.placement)
        assert(matching.size() == 1)
        if stored.next_due_day == day:
            assert(matching[0].qty == stored.cycle_required)
            due += 1
        else:
            assert(matching[0].qty == 0.0 and stored.next_due_day > day)
            later += 1
    assert(due > 0 and later > 0)
    var lower := b.purpose_base_floor(day)
    var projection := b.get_nominal_projection()
    for city in lower:
        for pid in lower[city]:
            var nominal: float = projection[city][pid].base_output
            assert(lower[city][pid] <= nominal + 1e-9 and lower[city][pid] >= 0.0)
    assert(expected == b.snapshot())
    print("MR-1 A-04 maintenance calendar, conservative base floor and pure forecast OK")
