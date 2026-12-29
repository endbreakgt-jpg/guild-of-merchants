extends "res://others/tests/gom_c02c_d1_market_run.gd"

const LOCAL := {"start_day": START, "price_policy": "local_v1", "land_policy": "direct_v1"}


func run() -> void:
    seed(40401)
    var expected := randi()
    seed(40401)
    guard_and_recovery()
    forced_registration()
    direct_checkpoint_validation()
    profit_retry()
    travel_fixture()
    assert(randi() == expected)
    print("D-2b land T1 complete")
    quit()


func guard_and_recovery() -> void:
    var probe := WorldScript.new()
    probe.external_trade_mode = "off"
    assert(not probe.select_economy_profile("economy_v1", LOCAL).ok)
    probe.finance_mode = "finite"
    for options in [{"land_policy": false}, {"land_policy": "unknown"}, {"carrier_cost_policy": -1},
        {"land_policy": "observe_v1", "carrier_cost_policy": "legacy_exempt_v1"}, {"price_policy": "closed_fixed"}]:
        assert(not probe.select_economy_profile("economy_v1", LOCAL.merged(options, true)).ok)
    probe.free()
    var world := make_world(LOCAL)
    var opening := world.make_market_trial_checkpoint_json()
    assert(world.traders.size() == 9 and WorldScript.LandTrial.total(WorldScript.LandTrial.funds(world)) == 94700)
    assert(not world.select_economy_profile("economy_v1", LOCAL).ok)
    assert(not world.prepare_market_trial_day(120).ok and not world.step_market_trial_day(120, {"RE0001": {"PR001": 1}}).ok)
    assert(not world.save_to_slot(54))
    var signals := [0]
    world.world_updated.connect(func(): signals[0] += 1)
    for stage in ["production", "household", "service", "price", "commit"]:
        assert(not world.step_land_trial_day(120, "off", stage).ok)
        assert(signals[0] == 0 and opening == world.make_market_trial_checkpoint_json(), stage)
    for stage in ["land_after_core", "land_settlement"]:
        assert(not world.step_land_trial_day(120, "off", stage).ok)
        assert(world.day == 120 and world.make_market_trial_checkpoint_json().is_empty())
        assert(not world.step_land_trial_day(121).ok and not world.step_land_trial_day(120).ok)
        assert(world.restore_market_trial_checkpoint_json(opening).ok)
        assert(world.make_market_trial_checkpoint_json() == opening)
    assert(signals[0] == 2)
    assert(world.step_land_trial_day(120).ok)
    var stored := world.make_market_trial_checkpoint()
    var digest := world.make_market_trial_checkpoint_json()
    for defect in ["signature", "funds", "cargo", "phase", "order", "forecast", "id", "schema"]:
        var bad := stored.duplicate(true)
        match defect:
            "signature": bad.signature = "wrong"
            "funds": bad.core.funds.private.RE0001 = -1.0
            "cargo": bad.actors[0].cargo["PR001"] = 31
            "phase": bad.phase = "running"
            "order": bad.orders.next_id = 0
            "forecast": bad.forecast.RE0001.PR001.T = 1e8
            "id": bad.actors[0].id = bad.actors[1].id
            "schema": bad.schema = 2
        assert(not world.restore_market_trial_checkpoint(bad).ok and world.make_market_trial_checkpoint_json() == digest, defect)
    assert(not world.restore_market_trial_checkpoint_json("{broken").ok)
    var exempt := make_world(LOCAL.merged({"carrier_cost_policy": "legacy_exempt_v1"}))
    assert(not exempt.restore_market_trial_checkpoint_json(digest).ok)
    exempt.free()
    world.free()
    print("A-01/A-07/A-08 component rollback, partial stop, schema and guard fixtures OK")


func forced_registration() -> void:
    var world := make_world(LOCAL)
    var actor: Dictionary = world.traders[0]
    var src: String = actor.city
    var dst := ""
    var pid := ""
    for neighbor in world.adj[src]:
        for item in world.stock[src]:
            if not world.stock[neighbor].has(item) and world.products[item].size <= actor.cap:
                dst = neighbor
                pid = item
                break
        if not pid.is_empty():
            break
    assert(not pid.is_empty())
    var base: float = world.products[pid].base
    world.stock[src][pid].qty = world.stock[src][pid].target + 12
    world._land.phase = "running"
    world._land.level = "core"
    world._land.event_day = world.day
    assert(world._land.project(world).ok)
    # Controlled buyer requirement for a product below the natural registration threshold.
    var forecast: Dictionary = world._land.forecast[dst][pid]
    forecast.replenishment_target = 1.0 - 2.220446049250313e-16
    var subunit: Dictionary = world._land.basis(world, dst, pid, {})
    assert(subunit.additional_need < 1.0 and subunit.buy_floor == 0)
    forecast.merge({"replenishment_target": 6.0, "P": 6.0, "additional_need": 6.0, "buy_floor": 6}, true)
    world._orders.evaluate(world, world._land.forecast)
    var quote := world._commission_offer(actor, src, dst, pid, {}, actor.cap, 0, "fixture", 2, "purchase")
    assert(not quote.is_empty() and quote.quantity > 0)
    assert(not world.stock[dst].has(pid) and world.get_bid_price(dst, pid) == base)
    var before := WorldScript.LandTrial.funds(world)
    var old_stock: float = world.stock[src][pid].qty
    var old_book := world.get_order_state()
    var outdated := quote.duplicate()
    outdated.origin_order_id += 1
    assert(not world._dispatch_commission(actor, outdated))
    assert(WorldScript.LandTrial.funds(world) == before and world.stock[src][pid].qty == old_stock and old_book == world.get_order_state())
    world._land.block_settlement_for_fixture = true
    assert(not world._dispatch_commission(actor, quote))
    assert(WorldScript.LandTrial.funds(world) == before and world.stock[src][pid].qty == old_stock and old_book == world.get_order_state())
    assert(not actor.enroute and actor.cargo.is_empty())
    world._land.block_settlement_for_fixture = false
    assert(world._dispatch_commission(actor, quote))
    var job: Dictionary = actor.carrier_job
    var arrival: int = actor.arrival_day
    var qty: int = job.quantity
    var job_id: int = job.job_id
    assert(not world.stock[dst].has(pid) and actor.cargo[pid] == qty)
    assert(world.stock[src][pid].qty == old_stock - qty)
    assert(job.reserved_goods == base * qty and job.reserved_reward > 0.0)
    assert(WorldScript.LandTrial.total(WorldScript.LandTrial.funds(world)) == WorldScript.LandTrial.total(before))
    # Remove the accepted order. Delivery must follow escrow and physical custody.
    var empty := world.get_order_state()
    empty.orders.clear()
    world._orders.restore(empty)
    world._land.phase = "complete"
    for date in range(120, arrival + 1):
        var result := world.step_land_trial_day(date)
        assert(result.ok, str(result))
        if date == arrival:
            assert(not result.core.flows[dst].has(pid))
            var found := false
            for event in result.events:
                if event.type == "carrier_arrive" and event.movement.get("job_id") == job_id:
                    found = true
            assert(found, str(result.events))
    var info := world.get_market_trial_price_info(dst, pid)
    assert(info.registered and info.mid == base and info.registered_day == arrival)
    assert(world.get_market_trial_price_history(dst, pid) == {str(arrival): base})
    var saved := world.make_market_trial_checkpoint_json()
    var restored := make_world(LOCAL)
    assert(restored.restore_market_trial_checkpoint_json(saved).ok)
    assert(restored.make_market_trial_checkpoint_json() == saved)
    var first := world.step_land_trial_day(arrival + 1, "off")
    var second := restored.step_land_trial_day(arrival + 1, "off")
    assert(first.ok and second.ok and restored.make_market_trial_checkpoint_json() == world.make_market_trial_checkpoint_json())
    assert(world.get_market_trial_price_history(dst, pid).size() == 2)
    restored.free()
    world.free()
    print("A-02/A-03/A-04/A-06/A-08 forecast-only quote, stale quote and actual inbound market registration OK")


func direct_checkpoint_validation() -> void:
    for origin in ["purchase", "sale"]:
        var continuous := make_world(LOCAL)
        var index := -1
        while index < 0 and continuous.day < 164:
            assert(continuous.step_land_trial_day(continuous.day + 1, "off").ok)
            for i in range(continuous.traders.size()):
                if continuous.traders[i].get("carrier_job", {}).get("order_origin") == origin:
                    index = i
                    break
        assert(index >= 0, origin)
        var complete := continuous.make_market_trial_checkpoint()
        var encoded := continuous.make_market_trial_checkpoint_json()
        var delivery: int = complete.actors[index].arrival_day
        var resumed := make_world(LOCAL)
        assert(resumed.restore_market_trial_checkpoint_json(encoded).ok)
        assert(resumed.make_market_trial_checkpoint_json() == encoded)
        var changes := [0]
        resumed.world_updated.connect(func(): changes[0] += 1)
        for defect in ["zero", "negative", "fractional", "job_id", "missing_order", "order_id", "order_date",
            "origin", "product", "source", "destination", "cargo", "capacity", "planned", "goods_payer",
            "reward_payer", "goods_escrow", "reward_escrow", "reward", "mixed_escrow_key"]:
            var bad := complete.duplicate(true)
            var carrier: Dictionary = bad.actors[index]
            var job: Dictionary = carrier.carrier_job
            var primary := "buy_order_id" if origin == "purchase" else "sell_order_id"
            match defect:
                "zero":
                    # Keep the goods and funds totals unchanged to exercise validation of the job itself.
                    bad.core.stock[job.source_city][job.product_id].qty += job.quantity
                    bad.core.funds.private[job.goods_payer[1]] += job.reserved_goods
                    bad.core.funds.private[job.reward_payer[1]] += job.reserved_reward
                    carrier.cargo[job.product_id] = 0
                    job.merge({"quantity": 0, "capacity_used": 0, "goods_amount": 0.0,
                        "reserved_goods": 0.0, "reward": 0.0, "reserved_reward": 0.0}, true)
                    if origin == "purchase":
                        assert(WorldScript.Finance.valid_commercial_job(job))
                "negative": job.quantity = -1
                "fractional": job.quantity += 0.5
                "job_id": job.job_id = bad.next_job_id
                "missing_order": job.erase(primary)
                "order_id": job[primary] = bad.orders.next_id
                "order_date": job.order_created_day = job.departure_day + 1
                "origin": job.order_origin = "other"
                "product": job.product_id = "unknown"
                "source": job.source_city = job.destination_city
                "destination": job.destination_city = job.source_city
                "cargo": carrier.cargo[job.product_id] = 0
                "capacity": job.capacity_used = 0
                "planned": job.planned_qty = 0
                "goods_payer": job.goods_payer[1] = job.source_city
                "reward_payer": job.reward_payer[1] = "unknown"
                "goods_escrow": job.reserved_goods = 0.0
                "reward_escrow": job.reserved_reward = 0.0
                "reward":
                    bad.core.funds.private[job.reward_payer[1]] += 1.0
                    job.reward -= 1.0
                    job.reserved_reward -= 1.0
                "mixed_escrow_key": job.movement_id = "mixed"
            var result := resumed.restore_market_trial_checkpoint_json(WorldScript.LandTrial.write_json(bad))
            assert(not result.ok, "%s/%s" % [origin, defect])
            assert(changes[0] == 0 and resumed.make_market_trial_checkpoint_json() == encoded, defect)
        var delivered := false
        for date in range(continuous.day + 1, delivery + 2):
            var left := continuous.step_land_trial_day(date, "core")
            var right := resumed.step_land_trial_day(date, "core")
            assert(left.ok and right.ok, str([left.get("error"), right.get("error")]))
            assert(continuous.make_market_trial_checkpoint_json() == resumed.make_market_trial_checkpoint_json())
            for event in right.events:
                if event.type == "carrier_arrive" and event.movement.get("job_id") == complete.actors[index].carrier_job.job_id:
                    delivered = date == delivery
        assert(delivered, origin)
        continuous.free()
        resumed.free()
    print("A-08 direct purchase and sale checkpoints: 40 malformed restores rejected, delivery and next day unchanged")


func profit_retry() -> void:
    var world := make_world(LOCAL)
    var npc: Dictionary = world.traders[3]
    var src: String = npc.city
    var dst := "RE0024"
    var pid := "PR083"
    assert(dst in world.adj[src] and world.stock[src].has(pid) and world.stock[dst].has(pid))
    world._land.phase = "running"
    world._land.level = "core"
    world._land.event_day = world.day
    assert(world._land.project(world).ok)
    world.stock[src][pid].qty = 20.0
    world.stock[dst][pid].qty = 0.0
    world._land.forecast[dst][pid].acceptance_target = 4.0
    var ask := world.get_ask_price(src, pid)
    var bid := world.get_bid_price(dst, pid)
    var cash: float = npc.cash
    world._plan_and_depart(npc, {"dest": dst, "pid": pid, "qty": 1})
    assert(npc.enroute and npc.cargo[pid] == 1 and npc.purchase_unit_price == ask)
    assert(npc.cash < cash - ask and world.stock[src][pid].qty == 19.0)
    world.day = npc.arrival_day
    world.stock[dst][pid].qty = 4.0
    world._arrive_and_trade(npc)
    assert(not npc.enroute and npc.cargo[pid] == 1 and npc.unsold_since == world.day)
    var before_sale: float = npc.cash
    var before_tax: float = world.cities[dst].funds
    world.stock[dst][pid].qty = 3.0
    world._finite_npc_sale(npc, "fixture_retry")
    assert(npc.cargo[pid] == 0 and not npc.has("unsold_since") and world.stock[dst][pid].qty == 4.0)
    var tax := bid * world.get_trade_tax_rate(dst)
    assert(is_equal_approx(npc.cash, before_sale + bid - tax))
    assert(is_equal_approx(world.cities[dst].funds, before_tax + tax))
    world.free()
    print("A-06 profit ask, admission cap, unsold custody, retry and tax fixture OK")


func travel_fixture() -> void:
    for cost in ["paid_v1", "legacy_exempt_v1"]:
        var w := make_world(LOCAL.merged({"carrier_cost_policy": cost}))
        var npc: Dictionary = w.traders[0]
        var src: String = npc.city
        var dst: String = w.adj[src][0]
        w.city_private[src] += npc.cash - 0.25
        npc.cash = 0.25
        w._land.phase = "running"
        var opening := WorldScript.LandTrial.funds(w)
        var moved := w._depart_empty_carrier(npc, {"movement_kind": "empty", "source_city": src,
            "destination_city": dst, "days": w._route_days(src, dst), "score": 1.0})
        if cost == "paid_v1":
            assert(not moved and WorldScript.LandTrial.funds(w) == opening and not npc.enroute)
        else:
            assert(moved and npc.enroute and npc.cash == 0.0)
            var payment: Dictionary = npc.carrier_job.recirculation_travel
            assert(payment.quoted > 0.25 and payment.paid == 0.25)
            assert(is_equal_approx(WorldScript.LandTrial.total(WorldScript.LandTrial.funds(w)), WorldScript.LandTrial.total(opening)))
        w.free()
    print("A-07 paid rejection and actual partial legacy exemption for an empty trip OK")
