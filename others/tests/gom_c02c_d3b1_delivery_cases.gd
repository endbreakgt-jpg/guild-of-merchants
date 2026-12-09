extends SceneTree

const SANDBOX = preload("res://scenes/d3a_sandbox.tscn")
const Finance = preload("res://scripts/finance_system.gd")


func _initialize() -> void:
    call_deferred("_run")


func _run() -> void:
    var scene = SANDBOX.instantiate()
    scene.order_policy = "floor_v1"
    scene.contract_mode = "procurement_v1"
    root.add_child(scene)
    var w: World = scene.world
    assert(w.d3a_step_day().ok)
    var board := w.d3b_contract_board()
    assert(board.size() >= 3)
    var offer: Dictionary = {}
    for choice in board:
        if choice.payload.size + choice.payload.capacity <= 40:
            offer = choice
            break
    assert(not offer.is_empty())
    var accepted := w.d3b_contract_accept(offer.id, w.d3b_contract_quote(offer.id))
    assert(accepted.ok)
    var p: Dictionary = offer.payload
    var source: String = w.adj[p.dst][0]
    w.player.city = p.dst # Fixture positioning; cargo is acquired by real market transactions.
    _make_supply(w, p.dst, p.pid, 1)
    _buy(w, p.pid, 1)
    w.player.city = source
    _make_supply(w, source, p.pid, p.qty)
    assert(w._player_contracts.eligible_cargo(w, p.pid, p.dst) == 0)
    _buy(w, p.pid, p.qty)
    var entry: Dictionary = w._player_contracts._active[offer.id]
    assert(w._player_contracts.eligible_cargo(w, p.pid, p.dst) == p.qty)
    w.player.city = p.dst
    var frozen := w.d3b_contract_checkpoint()
    w._land.block_settlement_for_fixture = true
    assert(w._player_contracts.deliver_at_arrival(w).is_empty())
    assert(w.d3b_contract_checkpoint() == frozen)
    w._land.block_settlement_for_fixture = false
    w.player.city = source
    var move := w.d3a_quote_move(p.dst)
    assert(move.ok)
    entry.deadline = w.day + move.days # Reach the exact deadline in the real arrival path.
    w.rep_by_province[offer.issuer_province] = 99.5
    var credit_event := []
    w.player_arrived.connect(func(city): credit_event.append([city, entry.status, entry.credit_applied]))
    assert(w.d3a_depart(move).ok)
    var result := {}
    for i in range(move.days):
        result = w.d3a_step_day("core")
        assert(result.ok)
    assert(w.player.city == p.dst and entry.resolved_day == entry.deadline and entry.status == "DONE")
    assert(entry.credit_applied == 0.5 and credit_event == [[p.dst, "DONE", 0.5]])
    assert(w.player.cargo[p.pid] == 1 and w._player_contracts._origins[p.pid] == {p.dst: 1})
    assert(entry.reservation.is_empty() and Finance.available(w, entry.escrow) < 0)
    assert(w._player_contracts.deliver_at_arrival(w).is_empty())
    assert(_result_funds(w, result))

    w.player.city = "RE0001"
    var secondary := []
    for row in w.d3b_contract_board():
        var quote := w.d3b_contract_quote(row.id)
        if quote.ok and w.d3b_contract_accept(row.id, quote).ok:
            secondary.append(row)
        if secondary.size() == 2:
            break
    assert(secondary.size() == 2)
    var cancel := w.d3b_contract_cancel_quote(secondary[0].id)
    var cancelled := w.d3b_contract_cancel(secondary[0].id, cancel)
    assert(cancelled.ok and not w.d3b_contract_cancel(secondary[0].id, cancel).ok)
    assert(cancelled.receipt.credit_delta == -1.0)
    assert(w.player.cargo[p.pid] == 1)
    var expired: Dictionary = w._player_contracts._active[secondary[1].id]
    expired.deadline = w.day
    var step := w.d3a_step_day("core")
    assert(step.ok and expired.status == "EXPIRED" and expired.credit_applied == -1.0)
    assert(expired.resolved_day == expired.deadline + 1 and expired.reservation.is_empty())
    assert(absf(w.LandTrial.total(w.LandTrial.funds(w)) - 94700.0) < 1e-6)
    assert(not w.restore_market_trial_checkpoint(w.make_market_trial_checkpoint()).ok and not w.save_to_slot(1))
    scene.free()
    print("A-04 arrival delivery, origin exclusion, atomic failure, cancel, expiry and bounded credit OK")
    quit()


func _make_supply(w: World, city: String, pid: String, qty: int) -> void:
    if w.stock[city].has(pid):
        w.stock[city][pid].qty = maxf(w.stock[city][pid].qty, qty)
    else:
        w._market_trial.register_market(city, pid, qty, w.stock, w.price)


func _buy(w: World, pid: String, qty: int) -> void:
    var quote := w.quote_player_trade("buy", pid)
    assert(quote.ok and quote.limit >= qty)
    assert(w.d3a_trade("buy", pid, qty, quote).ok)


func _result_funds(w: World, result: Dictionary) -> bool:
    var after := w.LandTrial.funds(w)
    return result.sandbox_final_funds == after and absf(w.LandTrial.total(after) - 94700.0) < 1e-6
