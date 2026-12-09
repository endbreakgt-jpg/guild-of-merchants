extends SceneTree

const SANDBOX = preload("res://scenes/d3a_sandbox.tscn")


func _initialize() -> void:
    call_deferred("_run")


func _run() -> void:
    var scene = SANDBOX.instantiate()
    scene.order_policy = "floor_v1"
    scene.contract_mode = "procurement_v1"
    root.add_child(scene)
    var world: World = scene.world
    assert(world != null and world.day == 119 and world.player.city == "RE0001")
    assert(world.player.cash == 500.0 and world.player.cap == 40)
    assert(world.LandTrial.total(world.LandTrial.funds(world)) == 94700.0)
    assert(world.d3b_contract_board().is_empty())
    assert(world.d3a_step_day().ok and world.day == 120)
    var ledger = world._player_contracts
    var before: Dictionary = ledger.snapshot()
    var funds := world.LandTrial.funds(world)
    var cargo := world.d3a_quantities()
    var offers := world.d3b_contract_board()
    assert(not offers.is_empty(), "Day 120 must exercise the real board")
    var active_ids := {}
    for city in world.cities:
        var local: Array = ledger.board(city)
        var rank := world._contracts_city_rank(city)
        assert(local.size() <= clampi(2 + floori(float(rank) / 3.0), 3, 5))
        for offer in local:
            assert(not active_ids.has(offer.id))
            active_ids[offer.id] = true
            assert(offer.board_city == city and offer.kind == "procurement" and offer.status == "OFFERED")
            var p: Dictionary = offer.payload
            assert(p.dst != offer.board_city and world.get_city_province_id(p.dst) == offer.issuer_province)
            assert(p.capacity == p.qty * p.size and p.capacity <= 30)
            assert(offer.posted_day == 120 and offer.offer_until <= offer.deadline)
            assert(offer.deadline - 120 in range(8, 21))
            assert(offer.reward.tax == 0 and is_equal_approx(offer.reward.goods, p.qty * p.bid))
            assert(is_equal_approx(offer.reward.fee, 3.0 + 0.25 * p.capacity * p.transport_days))
            assert(not p.has("source") and not p.has("stock"))
    var id: int = offers[0].id
    seed(42)
    var expected := randi()
    seed(42)
    offers[0].payload.qty = -1
    ledger.update_boards(world)
    assert(randi() == expected and before == ledger.snapshot())
    assert(world.d3b_contract_board()[0].id == id and world.d3b_contract_board()[0].payload.qty > 0)
    assert(funds == world.LandTrial.funds(world) and cargo == world.d3a_quantities())
    assert(world.d3a_depart(world.d3a_quote_move("RE0003")).ok)
    assert(world.d3b_contract_board().is_empty())
    print("A-01/A-02 contract mode, real opening board, caps, copy, daily gate and nonmutation OK")
    scene.free()
    quit()
