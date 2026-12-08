extends "res://others/tests/gom_c02c_d1_market_cases.gd"

const Prices = preload("res://scripts/market_price_system.gd")
const LOCAL := {"price_policy": "local_v1"}
const SENSITIVE := {"price_policy": "local_sensitive_v1"}


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 2 and OS.has_environment("XDG_DATA_HOME"))
    formula_cases()
    startup_and_timing()
    atomic_local()
    checkpoints(args[0], args[1])
    print("D-2a T1 cases complete")
    quit()


func formula_cases() -> void:
    for item in [[0.0, 0.25, 12.5, 10.25], [0.3, 0.25, 10.0, 10.0], [1.0, 0.25, 5.0, 9.5],
        [0.0, 0.75, 17.5, 10.75], [0.3, 0.75, 10.0, 10.0], [1.0, 0.75, 5.0, 9.5]]:
        var result := Prices.calculate(10.0, 0.3, item[0], 10.0, 0.2, item[1], "other")
        near(result.local_target, item[2])
        near(result.mid, item[3])
    var centered := Prices.calculate(10.0, 0.0, 1e300, 10.0, 0.2, 0.75, "other")
    assert(centered.mid == 10.0 and centered.shortage == 0.0)
    var saturated := Prices.calculate(10.0, 1e-300, 1e300, 5.0, 0.2, 0.75, "fresh")
    assert(saturated.mid == 5.0 and saturated.shortage == 0.0)
    var expected := {"fresh": 11.0, "food": 10.375, "textile": 10.2, "metal": 10.075, "spice_dye": 10.125, "other": 10.25}
    for category in expected:
        var row := Prices.calculate(10.0, 0.3, 0.0, 10.0, 0.2, 0.25, category)
        near(row.mid, expected[category])
        near(row.ema, 0.44)
        near(row.spread, 0.144)
        near(row.bid, row.mid * 0.928)
        near(row.ask, row.mid * 1.072)
    for invalid in [-1.0, NAN, INF]:
        assert(Prices.calculate(10.0, invalid, 0.0, 10.0, 0.0, 0.25, "fresh").is_empty())
        assert(Prices.calculate(10.0, 0.3, invalid, 10.0, 0.0, 0.25, "fresh").is_empty())
        assert(Prices.calculate(10.0, 0.3, 0.0, 10.0, invalid, 0.25, "fresh").is_empty())
    for mid in [4.999, 20.001, INF]:
        assert(Prices.calculate(10.0, 0.3, 0.0, mid, 0.0, 0.25, "fresh").is_empty())
    assert(Prices.calculate(10.0, 0.3, 0.0, 20.0, 0.0, 0.25, "fresh").mid < 20.0)
    assert(Prices.calculate(10.0, 0.3, 0.0, 10.0, 0.0, 0.25, "unknown").is_empty())
    print("A-02 price, subunit and zero targets, overflow, EMA and quote fixtures OK")


func startup_and_timing() -> void:
    var probe := WorldScript.new()
    probe.external_trade_mode = "off"
    for invalid in [false, 1, {}, "local", null]:
        assert(not probe.select_economy_profile("economy_v1", {"price_policy": invalid}).ok)
    for setting in {"external_trade_mode": "external", "order_mode": "mixed_v1", "warehouse_mode": "basic_v1"}:
        var original: Variant = probe.get(setting)
        probe.set(setting, {"external_trade_mode": "external", "order_mode": "mixed_v1", "warehouse_mode": "basic_v1"}[setting])
        assert(not probe.select_economy_profile("economy_v1", LOCAL).ok)
        probe.set(setting, original)
    probe.add_child(Node.new())
    assert(not probe.select_economy_profile("economy_v1", LOCAL).ok)
    probe.free()
    var fixed := configured()
    var explicit := configured({"price_policy": "closed_fixed"})
    var local := configured(LOCAL)
    var sensitive := configured(SENSITIVE)
    var a := fixed.make_market_trial_checkpoint()
    var b := local.make_market_trial_checkpoint()
    assert(a == explicit.make_market_trial_checkpoint() and a.schema == 1 and not a.has("price_state"))
    assert(b.schema == 2 and b.price_policy == "local_v1" and b.stock == a.stock and b.price == a.price and b.funds == a.funds)
    assert(local.get_market_trial_nominal() == fixed.get_market_trial_nominal())
    assert(sensitive.get_market_trial_price_parameters().k == 0.75 and not local.select_economy_profile("economy_v1", SENSITIVE).ok)
    var params := local.get_market_trial_price_parameters()
    assert(params.classes.size() == 82 and local.get_market_trial_catalog().products.size() == 93)
    var other := local.products.duplicate(true)
    other["PR999"] = other.PR001
    assert(not Prices.new().initialize("local_v1", other, local.stock, 119))
    params.classes.PR001 = "invalid"
    assert(local.get_market_trial_price_parameters().classes.PR001 == "other")
    var registered := 0
    for cid in b.stock:
        for pid in b.stock[cid]:
            var info := local.get_market_trial_price_info(cid, pid)
            assert(info.registered and not info.reference_only and info.local_target_reference_only and info.day == 119)
            assert(info.mid == info.base and info.target == a.stock[cid][pid].target)
            near(info.ema, 0.0 if info.target == 0.0 else maxf(0.0, 1.0 - info.qty / info.target))
            near(info.spread, 0.10 + 0.10 * info.ema)
            assert(local.get_market_trial_price_history(cid, pid) == {"119": info.mid})
            assert(fixed.get_bid_price(cid, pid) == info.base and fixed.get_ask_price(cid, pid) == info.base)
            registered += 1
    assert(registered == 738)
    var reference := local.get_market_trial_price_info(SAMPLE_CITY, "PR063")
    assert(reference.reference_only and not reference.registered and reference.spread == null and reference.local_target == null)
    assert(reference.bid == reference.base and reference.ask == reference.base)
    assert(local.get_market_trial_price_history(SAMPLE_CITY, "PR063").is_empty())
    assert(local.get_market_trial_price_info(SAMPLE_CITY, "PR999").is_empty())
    assert(local.get_bid_price("RE9999", SAMPLE_PRODUCT) == 0.0)
    var fixed_first := fixed.step_market_trial_day(120)
    var first := local.step_market_trial_day(120)
    assert(first.ok and fixed_first.ok and explicit.step_market_trial_day(120) == fixed_first)
    for field in ["flows", "world", "industry", "household", "service"]:
        assert(first[field] == fixed_first[field], field)
    assert(local.stock == fixed.stock)
    var opening := local.price.duplicate(true)
    var second := local.step_market_trial_day(121)
    assert(second.ok and opening != local.price)
    var master := Master.new()
    assert(master.load_profile().ok)
    var independent := Household.new()
    assert(independent.configure(master, "res://data/economy_v1/household/", 120).ok)
    assert(second.household.desired_quantities == independent.get_price_projection(opening).quantities)
    assert(second.household.desired_quantities != independent.get_price_projection(local.price).quantities)
    assert(second.household.desired_quantities != independent.get_nominal_projection())
    assert(local.stock.RE0001.PR001.cons == b.stock.RE0001.PR001.cons)
    assert(not local.save_to_slot(54) and not local.load_from_slot(54))
    for world in [sensitive, local, explicit, fixed]:
        world.free()
    print("A-01/A-03 five entry modes, 738 markets and opening price for C OK")


func atomic_local() -> void:
    var world := configured(LOCAL)
    var before := world.make_market_trial_checkpoint_json()
    var signals := [0]
    world.world_updated.connect(func(): signals[0] += 1)
    seed(1792)
    var expected := randi()
    seed(1792)
    for failure in ["production", "household", "service", "price", "commit"]:
        var result := world.step_market_trial_day(120, {}, true, failure)
        assert(not result.ok and result.error.begins_with("injected"), str(result))
        assert(world.make_market_trial_checkpoint_json() == before and signals[0] == 0)
    assert(not world.step_market_trial_day(121).ok)
    assert(not world.step_market_trial_day(120, {SAMPLE_CITY: {"PR063": 1}}).ok)
    var base: float = world.price.RE0001.PR001
    for invalid in [base + 0.001, INF, -1.0, NAN]:
        world.price.RE0001.PR001 = invalid
        assert(not world.step_market_trial_day(120).ok)
    world.price.RE0001.PR001 = base
    for dirty in ["price", "qty", "funds", "day", "turn", "market"]:
        var prepared := world.prepare_market_trial_day(120)
        assert(prepared.ok)
        match dirty:
            "price": world.price.RE0001.PR001 += 0.001
            "qty": world.stock.RE0001.PR001.qty += 1.0
            "funds": world.city_private.RE0001 += 1.0
            "day": world.day += 1
            "turn": world.turn += 1
            "market": world.stock.RE0001["PR063"] = {}
        assert(not world.commit_market_trial_day(prepared.ticket).ok and signals[0] == 0)
        match dirty:
            "price": world.price.RE0001.PR001 = base
            "qty": world.stock = WorldScript.MarketTrial.read_checkpoint_json(before).stock
            "funds": world.city_private.RE0001 -= 1.0
            "day": world.day -= 1
            "turn": world.turn -= 1
            "market": world.stock.RE0001.erase("PR063")
    assert(world.make_market_trial_checkpoint_json() == before)
    var stale := world.prepare_market_trial_day(120)
    var latest := world.prepare_market_trial_day(120, {SAMPLE_CITY: {SAMPLE_PRODUCT: 0.3}})
    assert(stale.ok and latest.ok and not world.commit_market_trial_day(stale.ticket).ok)
    assert(not world.commit_market_trial_day(RefCounted.new()).ok)
    var committed := world.commit_market_trial_day(latest.ticket)
    assert(committed.ok and signals[0] == 1)
    near(committed.flows.RE0001.PR001.incoming, 0.3)
    assert(not world.commit_market_trial_day(latest.ticket).ok and not world.step_market_trial_day(120).ok)
    var saved := world.make_market_trial_checkpoint_json()
    world.get_market_trial_price_info(SAMPLE_CITY, SAMPLE_PRODUCT).mid = 9999.0
    world.get_market_trial_price_history(SAMPLE_CITY, SAMPLE_PRODUCT)["120"] = 9999.0
    world.make_market_trial_checkpoint().price_state.rows.RE0001.PR001.ema = 9999.0
    committed.prices.RE0001.PR001.mid = 9999.0
    assert(world.make_market_trial_checkpoint_json() == saved and randi() == expected)
    world.free()
    print("A-04 all five fault points, stale/foreign tickets, incoming, signal and RNG OK")


func checkpoints(fixture_dir: String, fixed_checkpoint: String) -> void:
    var local := configured(LOCAL)
    var reverse := configured(LOCAL.merged({"master_dir": fixture_dir.path_join("master"),
        "household_dir": fixture_dir.path_join("household"), "service_dir": fixture_dir.path_join("master")}))
    assert(local.make_market_trial_checkpoint() == reverse.make_market_trial_checkpoint())
    assert(local.step_market_trial_day(120) == reverse.step_market_trial_day(120))
    assert(local.make_market_trial_checkpoint() == reverse.make_market_trial_checkpoint())
    reverse.free()

    var old := FileAccess.get_file_as_string(fixed_checkpoint)
    var fixed := configured({"price_policy": "closed_fixed"})
    var fixed_continuous := configured()
    assert(not old.is_empty() and fixed.restore_market_trial_checkpoint_json(old).ok)
    for date in range(120, 168):
        assert(fixed_continuous.step_market_trial_day(date, {}, false).ok)
        if date == 164:
            assert(fixed.make_market_trial_checkpoint_json() == old)
            assert(fixed_continuous.make_market_trial_checkpoint_json() == old)
        elif date > 164:
            assert(fixed.step_market_trial_day(date, {}, false).ok)
            assert(fixed.make_market_trial_checkpoint_json() == fixed_continuous.make_market_trial_checkpoint_json())
    assert(not local.restore_market_trial_checkpoint_json(old).ok)
    assert(not fixed.restore_market_trial_checkpoint_json(local.make_market_trial_checkpoint_json()).ok)
    fixed.free()
    fixed_continuous.free()
    for date in range(121, 181):
        assert(local.step_market_trial_day(date, {}, false).ok)
        if date in [178, 179, 180]:
            var history := local.get_market_trial_price_history(SAMPLE_CITY, SAMPLE_PRODUCT)
            assert(history.size() == 60 and history.has(str(date - 59)) and not history.has(str(date - 60)))
            assert(history[str(date)] == local.get_mid_price(SAMPLE_CITY, SAMPLE_PRODUCT))
    var state := local.make_market_trial_checkpoint()
    var saved := local.make_market_trial_checkpoint_json()
    var restored := configured(LOCAL)
    assert(restored.restore_market_trial_checkpoint_json(saved).ok)
    assert(restored.make_market_trial_checkpoint_json() == saved)
    assert(local.step_market_trial_day(181) == restored.step_market_trial_day(181))
    assert(local.make_market_trial_checkpoint_json() == restored.make_market_trial_checkpoint_json())
    restored.free()
    var after := local.make_market_trial_checkpoint_json()
    for defect in ["price", "ema", "history_len", "history_day", "history_value", "extra_city", "extra_product",
        "day", "policy", "fingerprint", "price_fingerprint", "schema", "extra"]:
        var bad := state.duplicate(true)
        var row: Dictionary = bad.price_state.rows.RE0001.PR001
        match defect:
            "price": bad.price.RE0001.PR001 += 0.001
            "ema": row.ema = NAN
            "history_len": row.history.erase("180")
            "history_day":
                row.history["201"] = row.history["180"]
                row.history.erase("180")
            "history_value": row.history["121"] = 0.001
            "extra_city": bad.price_state.rows["RE9999"] = {}
            "extra_product": bad.price_state.rows.RE0001["PR999"] = row
            "day": bad.price_state.day += 1
            "policy": bad.price_policy = "local_sensitive_v1"
            "fingerprint": bad.fingerprint = "different master"
            "price_fingerprint": bad.price_fingerprint = "different class or coefficients"
            "schema": bad.schema = 1
            "extra": bad["prices_extra"] = {}
        assert(not local.restore_market_trial_checkpoint(bad).ok and local.make_market_trial_checkpoint_json() == after, defect)
    assert(not local.restore_market_trial_checkpoint_json("{broken").ok)
    var sensitive := configured(SENSITIVE)
    assert(not sensitive.restore_market_trial_checkpoint_json(saved).ok)
    sensitive.free()
    local.free()
    print("A-05/A-06 history window, reversed master, real D-1 JSON and 61-day exact restore OK")
