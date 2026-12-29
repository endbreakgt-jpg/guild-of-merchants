extends "res://others/tests/gom_c01b3ar2_purchase_cases.gd"

const Mixed = preload("res://scripts/mixed_transport.gd")

func run() -> void:
    assert(OS.has_environment("XDG_DATA_HOME"))
    var w = _world()
    w.enable_commission_logistics = false
    w.order_mode = "mixed_v1"
    assert(w.order_mode == "off")
    w.enable_commission_logistics = true
    w.order_mode = "mixed_v1"
    w.npc_recirculation_mode = "extended"
    w._initialize_npc_recirculation()
    w.logistics_demand_mode = "legacy"
    var npc: Dictionary = w.traders[0]
    var src: String = npc.city
    var dst := _configure_commission(w,npc)
    w.adj[src] = [dst]
    w.enable_industries = false
    w.logistics_target_fill_ratio = 1.0
    var wanted := ["PR001","PR002","PR004"]
    for pid in wanted:
        w._ensure_stock_record(src,pid)
        w._ensure_stock_record(dst,pid)
        w.stock[src][pid].qty = 100.0
        w.stock[dst][pid].qty = 0.0
        w.stock[dst][pid].target = 4.0
        w.price[src][pid] = 8.0
    w._orders.evaluate(w)
    var book: Dictionary = w.get_order_state()
    for key in book.orders.keys():
        var o: Dictionary = book.orders[key]
        if o.product_id not in wanted or o.city_id not in [src,dst]:
            book.orders.erase(key)
    book.orders.erase(src + "/PR001/sell")
    book.orders.erase(dst + "/PR004/buy")
    w._orders.restore(book)
    w.city_private[src] = 10000.0
    w.city_private[dst] = 10000.0
    var plan: Dictionary = w._best_commission(npc,src,w._commission_incoming(),0)
    assert(plan.jobs.size() == 3)
    var origins := {}
    for job in plan.jobs:
        origins[job.order_origin] = true
    assert(origins.has("purchase") and origins.has("sale"))
    var first: String = plan.jobs[0].product_id
    var normal_cap: int = npc.cap
    npc.cap = 5
    var short: Dictionary = w._best_commission(npc,src,w._commission_incoming(),0)
    var used := 0
    for quote in short.jobs:
        used += quote.quantity * maxi(1,w.products[quote.product_id].size)
    assert(used <= 5 and short.jobs.size() < plan.jobs.size())
    npc.cap = normal_cap
    w.city_private[dst] = 65
    var small: Dictionary = w._best_commission(npc,src,w._commission_incoming(),0)
    var total := 0.0
    for quote in small.jobs:
        total += quote.quantity * quote.quoted_goods_price
        if quote.order_origin == "purchase":
            total += quote.reward
    assert(small.jobs.size() < plan.jobs.size() and total <= 65)
    w.city_private[dst] = 10000.0
    var before := _snapshot(w)
    npc.cargo[first] = 1
    assert(w._best_commission(npc,src,w._commission_incoming(),0).is_empty())
    assert(not w._dispatch_commission(npc,plan))
    npc.cargo.erase(first)
    assert(before == _snapshot(w))
    w._next_order_job_id = 9007199254740990
    before = _snapshot(w)
    assert(not w._dispatch_commission(npc,plan) and before == _snapshot(w))
    w._next_order_job_id = 1
    var lost: String = plan.jobs[1].product_id
    w.stock[dst][lost].qty = 1000
    assert(w._dispatch_commission(npc,plan))
    var move: Dictionary = npc.carrier_job
    assert(move.jobs.size() == 2 and w._next_order_job_id == 3)
    assert(move.capacity_used == w._cargo_used(npc))
    assert(move.recirculation_travel.quoted == move.travel_cost.total)
    assert(move.jobs[0].basic_reward == w.logistics_reward_base and move.jobs[1].basic_reward == w.logistics_reward_base)
    assert(move.jobs[0].job_id != move.jobs[1].job_id)
    var confirmed: Dictionary = w._classified_incoming_cargo()[dst]
    for job in move.jobs:
        assert(confirmed[job.product_id].confirmed == job.quantity and confirmed[job.product_id].provisional == 0)
    assert(w.save_to_slot(1),w.save_message)
    assert(w.load_from_slot(1),w.save_message)
    npc = w.traders[0]
    move = npc.carrier_job
    var invalid: Dictionary = w._make_save_payload().duplicate(true)
    var bad_move: Dictionary = invalid.state.npc.traders[0].carrier_job
    bad_move.jobs[1].job_id = bad_move.jobs[0].job_id
    assert(w._save.prepare(invalid,w._save_defaults,w._master,w.turns_per_day).is_empty())
    for mode in ["dual_v1", "purchase_v1", "observe_v1", "off"]:
        assert(w.load_from_slot(1),w.save_message)
        w.order_mode = mode
        assert(w.save_to_slot(2) and w.load_from_slot(2),w.save_message)
        npc = w.traders[0]
        move = npc.carrier_job
        w.day = move.arrival_day
        w.city_private[dst] = 0
        var second: Dictionary = move.jobs[1]
        var reserved: float = second.reserved_reward
        second.reserved_reward = 0
        before = _snapshot(w)
        assert(not w._finish_carrier_leg(npc) and before == _snapshot(w))
        second.reserved_reward = reserved
        var source_cash: float = w.city_private[src]
        w.city_private.erase(src)
        before = _snapshot(w)
        assert(not w._finish_carrier_leg(npc) and before == _snapshot(w))
        w.city_private[src] = source_cash
        var amount: float = move.jobs[0].goods_amount + move.jobs[1].goods_amount
        assert(w._finish_carrier_leg(npc) and not w._finish_carrier_leg(npc))
        assert(is_equal_approx(w.city_private[src],source_cash+amount))
        assert(w._cargo_used(npc) == 0)
    w.free()
    _purchase_trace_failure("mixed_v1")
    print("MIXED CASES OK")
    quit()
