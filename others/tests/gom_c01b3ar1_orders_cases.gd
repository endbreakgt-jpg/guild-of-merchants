extends "res://others/tests/gom_c01b3a_industry_demand_cases.gd"

func run() -> void:
    assert(OS.has_environment("XDG_DATA_HOME") and not DirAccess.dir_exists_absolute("user://saves"))
    var w = _world()
    w.order_mode = "observe_v1"
    assert(w.get_order_state().orders.is_empty())
    w.traders.clear()
    var pid := "PR017"
    w.stock[Pilton].erase(pid)
    w._demand.city_overrides[Pilton] = {pid: 2.0}
    w.industries_by_city[Pilton] = []
    w._demand.product_overrides[pid] = 1.0
    var factor: float = w._rank_consume_mult(w.cities[Pilton].rank)
    w.city_private[Pilton] = 0
    var previous_id := 0
    var issued: int = w.day
    for qty in [8, 10, 5, 0, 500000]:
        w._demand.city_overrides[Pilton][pid] = (float(qty) + 0.25) / (w.logistics_demand_days * factor)
        w._orders.evaluate(w)
        var book: Dictionary = w.get_order_state()
        var key := "%s/%s/buy" % [Pilton, pid]
        if qty > 0:
            var o: Dictionary = book.orders[key]
            assert(o.desired_qty == qty and o.local_power == 0 and o.open_qty == qty)
            assert(not o.basis.registered and not w.stock[Pilton].has(pid))
            if qty == 8:
                previous_id = o.order_id
            elif qty == 500000:
                assert(o.order_id > previous_id and o.created_day == w.day)
            else:
                assert(o.order_id == previous_id and o.created_day == issued)
        else:
            assert(not book.orders.has(key))
        w._orders.evaluate(w)
        assert(w.get_order_state() == book)
        w.day += 1
    # Force reversed market targets and then flip the same pair to surplus.
    var rec: Dictionary = w.stock[Pilton][Wool]
    rec.prod = 0.0
    rec.target = 100
    rec.qty = 50
    w._demand.city_overrides[Pilton][Wool] = 0.0
    w.logistics_target_fill_ratio = 1.0
    w.commission_source_keep_ratio = 0.1
    w._orders.evaluate(w)
    var buy_key := "%s/%s/buy" % [Pilton, Wool]
    var sell_key := "%s/%s/sell" % [Pilton, Wool]
    var competing: Dictionary = w.get_order_state().orders
    assert(competing[buy_key].conflict and not competing.has(sell_key))
    rec.qty = 750000
    w.day += 1
    w._orders.evaluate(w)
    competing = w.get_order_state().orders
    assert(not competing.has(buy_key) and competing[sell_key].desired_qty > 740000)
    w._demand.city_overrides[Pilton][pid] = 1.0
    w.industries_by_city[Pilton] = [{"industry_id":"combined", "out_pid":Cloth,
        "out_per_day":1.0, "inputs":{pid:2.0}, "level":1}]
    w.day += 1
    w._orders.evaluate(w)
    var mixed: Dictionary = w.get_order_state().orders["%s/%s/buy" % [Pilton, pid]]
    var projection: Dictionary = w.get_logistics_demand(Pilton, pid)
    assert(mixed.reasons.has("household") and mixed.reasons.has("industry"))
    assert(mixed.open_qty == floori(projection.additional_need))
    w.enable_industries = false
    w.day += 1
    w._orders.evaluate(w)
    assert(not w.get_order_state().orders["%s/%s/buy" % [Pilton, pid]].reasons.has("industry"))
    var source: String = w.adj[Pilton][0]
    var item := {"city_id": source, "product_id": Wool, "open_qty": 1, "reference_price": 50,
        "partners": 0, "capacity_blocks": 0, "route_blocks": 0, "funds_blocks": 0,
        "margin_blocks": 0, "adjacent_qty": 0, "remote_qty": 0}
    var buyer := item.duplicate()
    buyer.city_id = Pilton
    w.logistics_reward_base = 12
    w.logistics_reward_per_cap_day = 0
    var budgets := {Pilton: 55, source: 12}
    var lanes := {source + "/" + Pilton: [true, 1, 100]}
    w._orders._quote(w, buyer, item, budgets, lanes)
    assert(buyer.adjacent_qty == 0 and item.adjacent_qty == 1)
    item.adjacent_qty = 0
    budgets[source] = 0
    w._orders._quote(w, buyer, item, budgets, lanes)
    assert(item.adjacent_qty == 0)
    w.free()
    w = _world()
    w.order_mode = "observe_v1"
    w.step_one_day()
    var original: Dictionary = w.get_order_state()
    assert(not original.orders.is_empty())
    assert(w.save_to_slot(1), w.save_message)
    w.step_one_day()
    assert(w.load_from_slot(1), w.save_message)
    assert(w.get_order_state() == original)
    var exposed: Dictionary = w.get_order_state()
    exposed.orders.clear()
    assert(w.get_order_state() == original)
    var nonfinite: Dictionary = w._make_save_payload()
    nonfinite.state.order_book.orders.values()[0].reference_price = INF
    assert(w._save.prepare(nonfinite, w._save_defaults, w._master, w.turns_per_day).is_empty())
    var path: String = w._slot_path(1)
    var good: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
    var state: Dictionary = w._extract_save_state().duplicate(true)
    for field in ["order_id", "desired_qty", "reference_price", "created_day", "city_id", "product_id", "duplicate", "next_id", "mode", "fraction", "future", "pair", "bad_key"]:
        var bad := good.duplicate(true)
        var orders: Dictionary = bad.state.order_book.orders
        var first: Dictionary = orders.values()[0]
        match field:
            "fraction":
                first.desired_qty = 1.5
                first.open_qty = 1.5
            "future":
                bad.state.order_book.last_day = w.day + 1
            "pair":
                var other: Dictionary = first.duplicate(true)
                other.order_type = "buy" if first.order_type == "sell" else "sell"
                other.order_id = bad.state.order_book.next_id
                bad.state.order_book.next_id += 1
                orders["%s/%s/%s" % [other.city_id, other.product_id, other.order_type]] = other
            "bad_key":
                orders["bad"] = first
            "duplicate":
                orders.values()[1].order_id = first.order_id
            "next_id":
                bad.state.order_book.next_id = first.order_id
            "mode":
                bad.meta.order_mode = "unknown"
            "city_id", "product_id":
                first[field] = "unknown"
            _:
                first[field] = -1
        _fixture(w, path, bad)
        assert(not w.load_from_slot(1))
        assert(w.get_order_state() == original and w._extract_save_state() == state)
    good.meta.erase("order_mode")
    good.state.erase("order_book")
    _fixture(w, path, good)
    assert(w.load_from_slot(1), w.save_message)
    assert(w.order_mode == "off" and w.get_order_state().orders.is_empty())
    w.free()
    var legacy = _world()
    legacy.order_mode = "observe_v1"
    legacy._orders.evaluate(legacy)
    var before: Dictionary = legacy.get_order_state()
    legacy.order_mode = "off"
    legacy.order_mode = "observe_v1"
    legacy._orders.evaluate(legacy)
    assert(legacy.get_order_state().orders.is_empty() and legacy.get_order_state().next_id == before.next_id)
    legacy.free()
    _failed_output()
    print("ORDER CASES OK")
    quit()

func _fixture(w, path: String, payload: Dictionary) -> void:
    var numbers := []
    w._save.collect_numbers(payload.state, numbers)
    payload.number_bits = Marshalls.variant_to_base64(numbers, false)
    _write_fixture(path, payload)

func _failed_output() -> void:
    var first = _world()
    var second = _world()
    for w in [first, second]:
        w.order_mode = "observe_v1"
        seed(40401)
        w.init_traders()
        w._weather_init_forecast()
    var file := FileAccess.open("user://exports", FileAccess.WRITE)
    assert(file != null)
    file.close()
    assert(not second.start_economy_trace())
    seed(40402)
    first.step_one_day()
    var next_random := randi()
    seed(40402)
    second.step_one_day()
    assert(randi() == next_random and first.get_order_state() == second.get_order_state())
    assert(first._extract_save_state() == second._extract_save_state())
    first.free()
    second.free()
