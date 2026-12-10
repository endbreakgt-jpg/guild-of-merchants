extends SceneTree

const PROFILE := {"start_day": 119, "land_seed": 40401, "price_policy": "local_v1",
    "land_policy": "mixed_relay_v1", "order_quantity_policy": "floor_v1"}
const OFF := {"market_reconstruction_mode": "off"}


func _initialize() -> void:
    call_deferred("_run")


func _state(w: World) -> Array:
    return [w._market_trial_options, w.economy_profile_status(), w.day, w.turn, w.stock, w.price,
        w.player, w.traders, w._market_trial_funds(), w.finance_mode, w.external_trade_mode].duplicate(true)


func _reject(w: World, profile: String, options: Dictionary, error: String) -> void:
    var before := _state(w)
    seed(34567)
    var expected := randi()
    seed(34567)
    var rejected := w.select_economy_profile(profile, options)
    assert(not rejected.ok and rejected.error == error, str(rejected))
    assert(randi() == expected and _state(w) == before)


func _world() -> World:
    var w := World.new()
    w.external_trade_mode = "off"
    w.finance_mode = "finite"
    return w


func _run() -> void:
    var implicit := _world()
    var explicit := _world()
    _reject(explicit, "legacy", OFF, "unknown economy profile or options")
    _reject(explicit, "future_profile", OFF, "unknown economy profile or options")
    var child := Node.new()
    explicit.add_child(child)
    _reject(explicit, "economy_v1", OFF, "D-1 requires a bare headless World")
    child.free()
    assert(not explicit.select_d3a_sandbox(root, "floor_v1").ok)

    assert(implicit.select_economy_profile("economy_v1", PROFILE).ok)
    var supplied := PROFILE.merged(OFF)
    var original := supplied.duplicate(true)
    assert(explicit.select_economy_profile("economy_v1", supplied).ok and supplied == original)
    assert(_state(implicit) == _state(explicit) and not explicit._market_trial_options.has("market_reconstruction_mode"))
    for invalid in ["on", "purpose_stock_v2", "observe_v1", "future_mode", "", "OFF", null, false, 0, [], {}, &"off"]:
        _reject(explicit, "economy_v1", {"start_day": 245, "market_reconstruction_mode": invalid},
            "unknown market_reconstruction_mode")
    _reject(explicit, "economy_v1", PROFILE.merged({"market_reconstruction_mode": "purpose_stock_v1"}),
        "purpose_stock_v1 requires standalone finite/local_v1/floor_v1/policy_default")
    _reject(explicit, "economy_v1", PROFILE.merged({"market_reconstruction_mode": "purpose_orders_v1"}),
        "purpose_stock_v1 requires standalone finite/local_v1/floor_v1/policy_default")
    _reject(explicit, "economy_v1", OFF.merged({"unknown_option": "off"}), "unknown D-1 option: unknown_option")

    var checkpoints := []
    var next_rng := []
    for w in [implicit, explicit]:
        seed(40401)
        root.add_child(w)
        assert(w.economy_profile_status().ok and w.economy_profile_status().profile == "economy_v1")
        var opening: String = w.make_market_trial_checkpoint_json()
        var reports := []
        for next_day in range(120, 122):
            var report: Dictionary = w.step_land_trial_day(next_day, "core")
            assert(report.ok, str(report))
            reports.append(report)
        var closing: String = w.make_market_trial_checkpoint_json()
        assert(not opening.is_empty() and not closing.is_empty() and not "market_reconstruction_mode" in closing)
        checkpoints.append([opening, closing, reports])
        next_rng.append(randi())
    assert(checkpoints[0] == checkpoints[1] and next_rng[0] == next_rng[1])
    _reject(explicit, "economy_v1", OFF, "the economy profile is locked after entering the tree")
    assert(explicit.make_market_trial_checkpoint_json() == checkpoints[1][1])
    assert(explicit.restore_market_trial_checkpoint_json(checkpoints[0][0]).ok)
    assert(explicit.make_market_trial_checkpoint_json() == checkpoints[0][0])

    implicit.free()
    explicit.free()
    print("MR-0 A-02 configuration, rejection, reports, checkpoint and RNG OK: ", next_rng[0])
    quit()
