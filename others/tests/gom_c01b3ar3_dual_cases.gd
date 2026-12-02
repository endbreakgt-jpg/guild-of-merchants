extends "res://others/tests/gom_c01b3ar2_purchase_cases.gd"

func run() -> void:
    assert(OS.has_environment("XDG_DATA_HOME"))
    var w = _world()
    w.enable_commission_logistics = false
    w.order_mode = "dual_v1"
    assert(w.order_mode == "off")
    w.enable_commission_logistics = true
    w.order_mode = "dual_v1"
    w.logistics_demand_mode = "legacy"
    w.logistics_target_fill_ratio = 1
    w.logistics_reward_base = 12
    w.logistics_reward_per_cap_day = 0
    var npc: Dictionary = w.traders[0]
    var src: String = npc.city
    var dst := _configure_commission(w, npc)
    npc.cap = 10
    w.price[src][Wool] = 5.0
    w._orders.evaluate(w)
    w.city_private[dst] = 55.0
    w.city_private[src] = 12.0
    var sale := _offer(w, npc, dst)
    assert(sale.order_origin == "sale" and sale.quantity == 10)
    w.city_private[dst] = 62.0
    assert(_offer(w, npc, dst).order_origin == "purchase") # both start with zero post-reserve headroom
    w.city_private[src] = 13.0
    assert(_offer(w, npc, dst).order_origin == "sale")
    w.city_private[src] = 11.0
    var before := _snapshot(w)
    assert(not w._dispatch_commission(npc, sale) and _snapshot(w) == before)
    assert(_offer(w, npc, dst).order_origin == "purchase")
    w.city_private[src] = 12.0
    w.city_private[dst] = 4.0
    assert(_offer(w, npc, dst).is_empty())
    w.city_private[dst] = 55.0
    var qty: float = w.stock[dst][Wool].qty
    w.stock[dst][Wool].qty = 11.0
    assert(_offer(w, npc, dst).is_empty())
    w.stock[dst][Wool].qty = qty
    w.price[src][Wool] = 1.2
    before = _snapshot(w)
    assert(not w._dispatch_commission(npc, sale) and _snapshot(w) == before)
    w.price[src][Wool] = 0.0
    w.logistics_reward_base = 0.0
    assert(_offer(w, npc, dst).order_origin == "purchase")
    w.price[src][Wool] = 5.0
    w.logistics_reward_base = 12.0
    # An absent opposite order does not block a sale driven by current demand.
    w._orders.allocate(dst, Wool, "buy", 100)
    assert(w._dispatch_commission(npc, sale))
    var job: Dictionary = npc.carrier_job
    assert(job.order_origin == "sale" and not job.has("buy_order_id"))
    assert(job.commissioner_id == src and job.payer_id == dst)
    assert(w.city_private[src] == 0 and w.city_private[dst] == 5)
    assert(npc.cargo[Wool] == 10 and job.reserved_goods == 50 and job.reserved_reward == 12)
    assert(w.save_to_slot(1), w.save_message)
    assert(w.load_from_slot(1), w.save_message)
    var forged: Dictionary = w._make_save_payload().duplicate(true)
    var saved_job: Dictionary = forged.state.npc.traders[0].carrier_job
    saved_job.erase("sell_order_id")
    assert(w._save.prepare(forged, w._save_defaults, w._master, w.turns_per_day).is_empty())
    saved_job.sell_order_id = job.sell_order_id
    saved_job.reward_payer[1] = dst
    assert(w._save.prepare(forged, w._save_defaults, w._master, w.turns_per_day).is_empty())
    for mode in ["purchase_v1", "observe_v1", "off"]:
        assert(w.load_from_slot(1), w.save_message)
        w.order_mode = mode
        assert(w.save_to_slot(2) and w.load_from_slot(2), w.save_message)
        npc = w.traders[0]
        w.day = npc.arrival_day
        w.stock[dst][Wool].qty = 100.0
        w.city_private[dst] = 0
        var cash: float = npc.cash
        assert(w._finish_carrier_leg(npc) and not w._finish_carrier_leg(npc))
        assert(w.city_private[src] == 50 and is_equal_approx(npc.cash, cash + 12))
    w.free()
    var legacy = _world("legacy")
    legacy.order_mode = "dual_v1"
    assert(legacy.order_mode == "off")
    legacy.free()
    _opposite_cap_accounting()
    _purchase_trace_failure("dual_v1")
    print("DUAL CASES OK")
    quit()

func _opposite_cap_accounting() -> void:
    var w = _world("accounting")
    w.order_mode = "dual_v1"
    var npc: Dictionary = w.traders[0]
    var src: String = npc.city
    var dst := _configure_commission(w, npc)
    npc.cap = 10
    w.logistics_target_fill_ratio = 1
    w.logistics_reward_base = 12
    w.logistics_reward_per_cap_day = 0
    w.price[src][Wool] = 1.2
    w._orders.evaluate(w)
    w.city_private[src] = 0.0
    w.city_private[dst] = 0.0
    var buy: Dictionary = w._orders.open_order(dst, Wool, "buy")
    w._orders.allocate(dst, Wool, "buy", buy.open_qty - 1)
    var failed: Dictionary = w._commission_offer(npc, src, dst, Wool, w._commission_incoming(), 10, 0,
        "commission_execution", 10, "sale")
    assert(failed.is_empty())
    w.price[src][Wool] = 5.0
    var sale := _offer(w, npc, dst)
    assert(sale.order_origin == "sale" and sale.quantity == 10)
    assert(w._dispatch_commission(npc, sale))
    assert(w._orders.open_order(dst, Wool, "buy").is_empty())
    assert(npc.carrier_job.buy_order_id == buy.order_id)
    assert(w.city_private[src] == -12 and w.city_private[dst] == -50)
    w.free()
