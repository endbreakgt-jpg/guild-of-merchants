extends SceneTree

const Infra = preload("res://scripts/mr5b_infra.gd")
const QueueRule = preload("res://scripts/mr5b_infra_queue.gd")
const Config = preload("res://scripts/mr5b_infra_config.gd")
const Finance = preload("res://scripts/finance_system.gd")
const Demand = preload("res://scripts/purpose_order_demand.gd")
const Book = preload("res://scripts/purpose_order_book.gd")


func _init() -> void:
    call_deferred("run")


func _make_order(src: String, dest: String, pid: String, qty: int, ask: float, bid: float, days_list: Array, edges: Array, cities: Array) -> Dictionary:
    var total_days := 0
    for d in days_list:
        total_days += int(d)
    var size := 5
    var fee := 0.05 * size * sqrt(total_days)
    var path := {
        "days": total_days,
        "root_days": sqrt(total_days),
        "edges": edges,
        "cities": cities,
        "lengths": days_list,
    }
    return {
        "buy": Book.key(dest, "household", pid, "buy"),
        "sell": Book.key(src, "free", pid, "sell"),
        "src": src,
        "dest": dest,
        "purpose": "household",
        "buy_id": 10,
        "sell_id": 20,
        "pid": pid,
        "payer": Demand.account(dest, "household"),
        "issued": 119,
        "size": size,
        "path": path,
        "fee": fee,
        "ask": ask,
        "bid": bid,
        "need": qty,
        "quantity": qty,
        "score": 1.0,
    }


func _apply_legs(balances: Dictionary, legs: Array) -> void:
    for leg in legs:
        var from_k := str(leg[0])
        var to_k := str(leg[1])
        var amt := float(leg[2])
        balances[from_k] = float(balances.get(from_k, 0.0)) - amt
        balances[to_k] = float(balances.get(to_k, 0.0)) + amt


func _escrow_sum(balances: Dictionary) -> float:
    var s := 0.0
    for k in balances:
        if k.begins_with("[\"escrow\""):
            s += float(balances[k])
    return s


func _test_flags() -> void:
    var empty := PackedStringArray([])
    assert(QueueRule.payment_mode(empty, "infra8", "i7") == "arrival")
    assert(QueueRule.payment_mode(empty, "infra8", "i6") == "arrival")
    assert(QueueRule.payment_mode(empty, "legacy", "i2") == "arrival")
    assert(QueueRule.payment_mode(PackedStringArray(["--mr5b2e1a5d3=dispatch"]), "infra8", "i7") == "dispatch")

    var bad_cases := [
        [PackedStringArray(["--mr5b2e1a5d3"]), "infra8", "i7"],
        [PackedStringArray(["--mr5b2e1a5d3="]), "infra8", "i7"],
        [PackedStringArray(["--mr5b2e1a5d3=arrival"]), "infra8", "i7"],
        [PackedStringArray(["--mr5b2e1a5d3=other"]), "infra8", "i7"],
        [PackedStringArray(["--mr5b2e1a5d3=dispatch", "--mr5b2e1a5d3=dispatch"]), "infra8", "i7"],
        [PackedStringArray(["--mr5b2e1a5d3=dispatch"]), "infra8", "i6"],
        [PackedStringArray(["--mr5b2e1a5d3=dispatch"]), "infra8", "i8"],
        [PackedStringArray(["--mr5b2e1a5d3=dispatch"]), "infra8", "i5"],
        [PackedStringArray(["--mr5b2e1a5d3=dispatch"]), "infra8", "i2"],
        [PackedStringArray(["--mr5b2e1a5d3=dispatch"]), "adjacent8", "i7"],
        [PackedStringArray(["--mr5b2e1a5d3=dispatch"]), "legacy", "i7"],
        [PackedStringArray(["--mr5b2e1a5d3=dispatch"]), "invalid", "i7"],
    ]
    for bc in bad_cases:
        assert(QueueRule.payment_mode(bc[0], bc[1], bc[2]) == "invalid", str(bc))
    # Also ensure Config.mode rejects invalid freight independently
    assert(Config.mode(PackedStringArray(["--mr5b2e1a5=infra8"])) == "infra8")


func _test_ab_exact_cash_and_relay_lifecycle() -> void:
    # A (arrival) vs B (dispatch) on identical 10G goods, 2-hop route (days 2+3=5)
    var ord := _make_order("RE0001", "RE0003", "PR053", 1, 10.0, 20.0, [2, 3], ["RT01", "RT02"], ["RE0001", "RE0002", "RE0003"])
    var fee: float = ord.fee
    var buyer_k := str(Demand.account("RE0003", "household"))
    var seller_k := str(Finance.private_account("RE0001"))
    var mid_k := str(Finance.private_account("RE0002"))
    var dest_k := str(Finance.private_account("RE0003"))

    var results := {}
    for is_dispatch in [false, true]:
        var label := "B"
        if not is_dispatch:
            label = "A"
        var bal := {buyer_k: 100.0, seller_k: 50.0, mid_k: 0.0}
        var pending := {}
        var legs_ship := []
        var ev_ship := {"day": 120, "jobs": [], "edges": []}
        assert(Infra.issue([ord], 1, ev_ship, pending, legs_ship, is_dispatch))
        var j: Dictionary = pending["1"]
        var goods_legs := 0
        var goods_to_seller_ship := 0.0
        for leg in legs_ship:
            if leg[3] in ["infra_goods", "infra_goods_dispatch"]:
                goods_legs += 1
                if str(leg[1]) == seller_k:
                    goods_to_seller_ship += float(leg[2])
        assert(goods_legs == 1)
        _apply_legs(bal, legs_ship)

        # Immediately after shipment
        var buyer_delta := float(bal[buyer_k]) - 100.0
        var seller_delta := float(bal[seller_k]) - 50.0
        var escrow_delta := _escrow_sum(bal)
        assert(absf(buyer_delta - (-(10.0 + fee))) < 1e-9)
        if is_dispatch:
            assert(absf(seller_delta - 10.0) < 1e-9)
            assert(absf(goods_to_seller_ship - 10.0) < 1e-9)
            assert(absf(escrow_delta - fee) < 1e-9)
            assert(j.get("payment_mode") == "dispatch")
            assert(not bal.has(str(Infra.pocket(1, false))))
        else:
            assert(absf(seller_delta - 0.0) < 1e-9)
            assert(absf(escrow_delta - (10.0 + fee)) < 1e-9)
            assert(not j.has("payment_mode"))

        # Track remaining freight in staged pocket mirror
        j.freight = float(bal[str(Infra.pocket(1, true))])
        if not is_dispatch:
            j.reserved_goods = float(bal[str(Infra.pocket(1, false))])
        else:
            j.reserved_goods = 0.0

        # Intermediate relay hop arrives on day 122 (wait/blockade carryover simulation)
        var legs_mid := []
        var ev_mid := {"day": 122, "jobs": [], "edges": []}
        Infra.unload(pending, ev_mid, legs_mid, is_dispatch)
        assert(j.state == "waiting" and j.wait_since == 122 and ev_mid.jobs.is_empty())
        for leg in legs_mid:
            assert(not leg[3] in ["infra_goods", "infra_goods_dispatch"])
        _apply_legs(bal, legs_mid)
        j.freight = float(bal[str(Infra.pocket(1, true))])
        var hop1_fee := fee * 2.0 / 5.0
        assert(absf(j.freight - (fee - hop1_fee)) < 1e-9)
        # Seller (RE0001) also owns hop1 origin endpoint -> receives hop1_fee / 2.0 freight share, NO extra goods!
        var seller_hop1_share := hop1_fee / 2.0
        assert(absf((float(bal[seller_k]) - 50.0) - (seller_delta + seller_hop1_share)) < 1e-9)

        # Resume after blockade/waiting on day 125 -> arrives day 128
        Infra.enter(j, 125)
        assert(j.state == "transit" and j.edge_eta == 128 and j.eta == 128)
        if is_dispatch:
            assert(j.reserved_goods == 0.0)
        else:
            assert(j.reserved_goods == 10.0)

        # Final arrival on day 128
        var legs_end := []
        var ev_end := {"day": 128, "jobs": [], "edges": []}
        Infra.unload(pending, ev_end, legs_end, is_dispatch)
        assert(j.state == "delivered" and not j.has("payment_mismatch"))
        var end_goods_legs := 0
        for leg in legs_end:
            if leg[3] in ["infra_goods", "infra_goods_dispatch"]:
                end_goods_legs += 1
        if is_dispatch:
            assert(end_goods_legs == 0)
        else:
            assert(end_goods_legs == 1)
        _apply_legs(bal, legs_end)

        # Final exact invariants: seller received +10G goods + hop1 origin freight share, escrows == 0, total cash == 150.0
        var total_cash := float(bal[buyer_k]) + float(bal[seller_k]) + float(bal[mid_k]) + _escrow_sum(bal)
        assert(absf(float(bal[seller_k]) - (60.0 + seller_hop1_share)) < 1e-9)
        assert(absf(_escrow_sum(bal)) < 1e-9)
        assert(absf(total_cash - 150.0) < 1e-9)
        results[label] = bal

    # Compare final balances of A and B: MUST be completely identical at delivery!
    for k in [buyer_k, seller_k, mid_k]:
        assert(absf(float(results["A"][k]) - float(results["B"][k])) < 1e-9, k)


func _test_split_multi_and_mode_mismatch() -> void:
    # Split shipment (quantity=3 -> contract=1, job_ids 1,2,3) + second order (job_id=4)
    var o1 := _make_order("RE0001", "RE0002", "PR053", 3, 10.0, 20.0, [2], ["RT01"], ["RE0001", "RE0002"])
    var o2 := _make_order("RE0004", "RE0002", "PR053", 1, 12.0, 20.0, [1], ["RT04"], ["RE0004", "RE0002"])
    var pending := {}
    var legs := []
    var ev := {"day": 120, "jobs": [], "edges": []}
    assert(Infra.issue([o1, o2], 1, ev, pending, legs, true))
    assert(pending.size() == 4)
    assert(pending["1"].contract == 1 and pending["2"].contract == 1 and pending["3"].contract == 1)
    assert(pending["4"].contract == 4)
    var dispatch_legs := 0
    for leg in legs:
        if leg[3] == "infra_goods_dispatch":
            dispatch_legs += 1
    assert(dispatch_legs == 4)

    # Unloading a dispatch unit under arrival mode MUST flag payment_mismatch!
    var clone_b: Dictionary = pending["1"].duplicate(true)
    var p_bad1 := {"1": clone_b}
    var ev_b1 := {"day": 122, "jobs": [], "edges": []}
    Infra.unload(p_bad1, ev_b1, [], false)
    assert(p_bad1["1"].has("payment_mismatch"))

    # Unloading an arrival unit under dispatch mode MUST flag payment_mismatch!
    var p_a := {}
    var ev_a := {"day": 120, "jobs": [], "edges": []}
    assert(Infra.issue([o2], 10, ev_a, p_a, [], false))
    var ev_b2 := {"day": 121, "jobs": [], "edges": []}
    Infra.unload(p_a, ev_b2, [], true)
    assert(p_a["10"].has("payment_mismatch"))


func _test_valid_unit_tamper_rejection() -> void:
    var b := Infra.new()
    b.roads = {"RT01": {"a": "RE0001", "b": "RE0002", "days": 2, "rank2": 10}}
    b.goods_filter = {"PR053": 5}
    b.payment_mode = "dispatch"
    b.dispatch_payment = true

    var o1 := _make_order("RE0001", "RE0002", "PR053", 1, 10.0, 20.0, [2], ["RT01"], ["RE0001", "RE0002"])
    var pending := {}
    var ev := {"day": 120, "jobs": [], "edges": []}
    assert(Infra.issue([o1], 1, ev, pending, [], true))
    var u: Dictionary = pending["1"]
    u.freight = u.fee
    u.reserved_goods = 0.0
    assert(b._valid_unit(u, 120))

    # Tampered reserved_goods in B mode -> rejected
    u.reserved_goods = u.goods
    assert(not b._valid_unit(u, 120))
    u.reserved_goods = 0.0

    # Tampered payment_mode in B mode -> rejected
    u.payment_mode = "arrival"
    assert(not b._valid_unit(u, 120))
    u.erase("payment_mode")
    assert(not b._valid_unit(u, 120))
    u.payment_mode = "dispatch"
    assert(b._valid_unit(u, 120))

    # In A mode, B unit and reserved_goods==0 must be rejected!
    b.payment_mode = "arrival"
    b.dispatch_payment = false
    assert(not b._valid_unit(u, 120))
    var p_a := {}
    var ev_a := {"day": 120, "jobs": [], "edges": []}
    assert(Infra.issue([o1], 2, ev_a, p_a, [], false))
    var ua: Dictionary = p_a["2"]
    ua.freight = ua.fee
    ua.reserved_goods = ua.goods
    assert(b._valid_unit(ua, 120))
    ua.reserved_goods = 0.0
    assert(not b._valid_unit(ua, 120))


func run() -> void:
    _test_flags()
    _test_ab_exact_cash_and_relay_lifecycle()
    _test_split_multi_and_mode_mismatch()
    _test_valid_unit_tamper_rejection()
    print("5d3 UNIT PASS")
    quit()
