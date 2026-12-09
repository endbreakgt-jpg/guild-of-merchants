extends SceneTree

const SANDBOX = preload("res://scenes/d3a_sandbox.tscn")
const Finance = preload("res://scripts/finance_system.gd")


func _initialize() -> void:
    call_deferred("_run")


func _run() -> void:
    for policy in ["floor_v1", "reorder_lot_v1"]:
        var scene = SANDBOX.instantiate()
        scene.order_policy = policy
        scene.contract_mode = "procurement_v1"
        root.add_child(scene)
        var w: World = scene.world
        assert(w.d3a_step_day().ok)
        var board := w.d3b_contract_board()
        assert(not board.is_empty(), policy)
        var offer: Dictionary = board[0]
        var id: int = offer.id
        assert(not w.d3b_contract_quote(float(id)).ok)
        var quote := w.d3b_contract_quote(id)
        assert(quote.ok)
        var entry: Dictionary = w._player_contracts._entries[id]
        var opening_city: String = w.player.city
        w.player.city = offer.payload.dst
        entry.board_city = offer.payload.dst
        var blocked_state := w.d3b_contract_checkpoint()
        assert(not w.d3b_contract_quote(id).ok)
        assert(not w.d3b_contract_accept(id, quote).ok)
        assert(w.d3b_contract_checkpoint() == blocked_state)
        entry.board_city = opening_city
        w.player.city = opening_city
        w.step_one_turn()
        assert(not w.d3b_contract_accept(id, quote).ok)
        quote = w.d3b_contract_quote(id)
        var state := w.make_market_trial_checkpoint_json()
        var ledger: Dictionary = w._player_contracts.snapshot()
        var mass := w.d3a_quantities()
        var p: Dictionary = offer.payload
        var initial_funds := w.LandTrial.funds(w)
        var ref := ["escrow", "player_contract:%d" % id, "reward"]
        var incoming: Dictionary = w._classified_incoming_cargo().get(p.dst, {}).get(p.pid, {})
        var order := w._orders.open_order(p.dst, p.pid, "buy")
        var real_arrivals := w._land.arrivals(w)
        var fixture_legs := [Finance.leg(offer.payer_account, ref, offer.reward.gross, "test")]
        var payout_legs := [Finance.leg(ref, Finance.actor(w.player, true), offer.reward.gross, "test")]
        assert(not Finance.accounts_exist(w, payout_legs, []))
        assert(not Finance.quote(w, fixture_legs, {"player_contract": {"id": id + 90000, "reserved_reward": 0.0}}).ok)
        w._land.block_settlement_for_fixture = true
        assert(not w.d3b_contract_accept(id, quote).ok)
        w._land.block_settlement_for_fixture = false
        assert(w.make_market_trial_checkpoint_json() == state and ledger == w._player_contracts.snapshot())
        assert(w.d3b_contract_accept(id, quote).ok)
        assert(not w.d3b_contract_accept(id, quote).ok and not w.d3b_contract_quote(id).ok)
        var left := w._orders.open_order(p.dst, p.pid, "buy")
        assert(left.get("open_qty", 0) == order.open_qty - p.qty)
        var current: Dictionary = w._classified_incoming_cargo()[p.dst][p.pid]
        assert(current.confirmed == incoming.get("confirmed", 0) + p.qty)
        if policy == "reorder_lot_v1":
            assert(current.unknown == incoming.get("unknown", 0) + p.qty)
        assert(real_arrivals == w._land.arrivals(w) and w.d3a_quantities() == mass)
        var final_funds := w.LandTrial.funds(w)
        assert(Finance.accounts_exist(w, payout_legs, []))
        assert(is_equal_approx(Finance.available(w, ref), offer.reward.gross))
        var payer := "/".join(offer.payer_account)
        assert(is_equal_approx(initial_funds[payer] - final_funds[payer], offer.reward.gross))
        assert(absf(w.LandTrial.total(final_funds) - 94700.0) < 1e-6)
        assert(w.d3a_step_day().ok and is_equal_approx(Finance.available(w, ref), offer.reward.gross))
        scene.free()
    print("A-03 both policies: escrow, staged failure, stale, live allocation and unknown ETA OK")
    quit()
