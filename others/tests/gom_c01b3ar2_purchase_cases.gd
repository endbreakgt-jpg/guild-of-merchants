extends "res://others/tests/gom_c01b3a_industry_demand_cases.gd"

func _snapshot(w) -> String:
    var payload: Dictionary = w._make_save_payload()
    payload.meta.erase("saved_at")
    return JSON.stringify(payload, "", true, true)

func _offer(w, npc: Dictionary, dst: String) -> Dictionary:
    return w._commission_offer(npc, npc.city, dst, Wool, w._commission_incoming(),
        npc.cap - w._cargo_used(npc), 0, "test")

func run() -> void:
    assert(OS.has_environment("XDG_DATA_HOME"))
    var w = _world()
    assert(w.order_mode == "off")
    w.enable_commission_logistics = false
    w.order_mode = "purchase_v1"
    assert(w.order_mode == "off")
    w.enable_commission_logistics = true
    w.order_mode = "purchase_v1"
    w.enable_commission_logistics = false
    assert(w.enable_commission_logistics and w.order_mode == "purchase_v1")
    w.logistics_demand_mode = "legacy"
    var first: Dictionary = w.traders[0]
    var dst := _configure_commission(w, first)
    var src: String = first.city
    var second: Dictionary = w.traders[1]
    second.city = src
    second.province_lock = false
    first.cap = 8
    second.cap = 6
    w.logistics_target_fill_ratio = 1.0
    w.stock[dst][Wool].target = 20
    w.city_private[dst] = 10000
    assert(_offer(w, first, dst).is_empty())
    var no_orders := _snapshot(w)
    w._plan_carrier_day(first, false)
    assert(_snapshot(w) == no_orders)
    var empty := {"movement_kind":"empty", "source_city":src, "destination_city":dst,
        "days":w._route_days(src,dst), "score":1}
    assert(w._depart_empty_carrier(first, empty))
    assert(first.cargo.values().all(func(q): return q == 0) and not first.carrier_job.has("job_id"))
    assert(w._next_order_job_id == 1 and w.get_order_state().orders.is_empty())
    # Restore the fixture after the isolated repositioning leg.
    first.enroute = false
    first.dest = ""
    first.erase("carrier_job")
    w._orders.evaluate(w)
    var buy: Dictionary = w._orders.open_order(dst, Wool, "buy")
    assert(buy.desired_qty == 20 and buy.open_qty == 20)
    var plan := _offer(w, first, dst)
    assert(plan.quantity == 8)
    var sell: Dictionary = w._orders.open_order(src, Wool, "sell")
    assert(not sell.is_empty())
    var original_sale: int = sell.open_qty
    var changed := plan.duplicate()
    changed.buy_order_id += 1
    var before := _snapshot(w)
    assert(not w._dispatch_commission(first, changed) and _snapshot(w) == before)
    w.city_private[dst] = 0.0
    before = _snapshot(w)
    assert(not w._dispatch_commission(first, plan) and _snapshot(w) == before)
    w.city_private[dst] = 10000
    w.stock[dst][Wool].qty = 20
    before = _snapshot(w)
    assert(not w._dispatch_commission(first, plan) and _snapshot(w) == before)
    w.stock[dst][Wool].qty = 0
    w._next_order_job_id = 9007199254740991
    before = _snapshot(w)
    assert(not w._dispatch_commission(first, plan) and _snapshot(w) == before)
    w._next_order_job_id = 1
    assert(w._dispatch_commission(first, plan))
    assert(w._orders.open_order(dst, Wool, "buy").open_qty == 12)
    assert(w.get_logistics_demand(dst, Wool).additional_need == 12)
    assert(w._dispatch_commission(second, _offer(w, second, dst)))
    assert(w._orders.open_order(dst, Wool, "buy").open_qty == 6)
    assert(w._orders.open_order(src, Wool, "sell").open_qty == original_sale - 14)
    assert(w.get_logistics_demand(dst, Wool).incoming_confirmed == 14)
    assert(first.carrier_job.buy_order_id == second.carrier_job.buy_order_id)
    assert(first.carrier_job.job_id != second.carrier_job.job_id)
    assert(w.save_to_slot(1), w.save_message)
    assert(w.load_from_slot(1), w.save_message)
    first = w.traders[0]
    second = w.traders[1]
    assert(w._next_order_job_id == 3 and w._orders.open_order(dst, Wool, "buy").open_qty == 6)
    var invalid: Dictionary = w._make_save_payload().duplicate(true)
    invalid.state.npc.traders[1].carrier_job.job_id = invalid.state.npc.traders[0].carrier_job.job_id
    assert(w._save.prepare(invalid, w._save_defaults, w._master, w.turns_per_day).is_empty())
    invalid.state.npc.traders[1].carrier_job.job_id = 2
    invalid.state.npc.traders[1].carrier_job.reward_payer[1] = src
    assert(w._save.prepare(invalid, w._save_defaults, w._master, w.turns_per_day).is_empty())
    var numbers := []
    w._save.collect_numbers(invalid.state, numbers)
    invalid.number_bits = Marshalls.variant_to_base64(numbers, false)
    _write_fixture(w._slot_path(3), invalid)
    before = _snapshot(w)
    assert(not w.load_from_slot(3) and _snapshot(w) == before)
    w.order_mode = "off"
    assert(w.get_order_state().orders.is_empty())
    assert(w.save_to_slot(2) and w.load_from_slot(2), w.save_message)
    first = w.traders[0]
    w.stock[dst][Wool].qty = 100
    w.city_private[dst] = 0
    var original_job: Dictionary = first.carrier_job.duplicate(true)
    w.day = original_job.arrival_day
    var source_cash: float = w.city_private[src]
    w.city_private.erase(src)
    before = _snapshot(w)
    assert(not w._finish_carrier_leg(first) and before == _snapshot(w))
    w.city_private[src] = source_cash
    assert(w._finish_carrier_leg(first) and not w._finish_carrier_leg(first))
    assert(is_equal_approx(w.city_private[src], source_cash + original_job.goods_amount))
    assert(first.cargo[Wool] == 0)
    w.free()
    var legacy = _world("legacy")
    legacy.order_mode = "purchase_v1"
    assert(legacy.order_mode == "off" and legacy.finance_mode == "legacy")
    legacy.free()
    _purchase_trace_failure()
    print("PURCHASE CASES OK")
    quit()

func _purchase_trace_failure(mode: String = "purchase_v1") -> void:
    var off = _world()
    var failed = _world()
    for w in [off, failed]:
        w.order_mode = mode
        seed(40401)
        w.init_traders()
        w._weather_init_forecast()
    var blocker := FileAccess.open("user://exports", FileAccess.WRITE)
    assert(blocker != null)
    blocker.close()
    assert(not failed.start_economy_trace())
    seed(40402)
    off.step_one_day()
    var next_rng := randi()
    seed(40402)
    failed.step_one_day()
    assert(randi() == next_rng and _snapshot(off) == _snapshot(failed))
    off.free()
    failed.free()
