extends SceneTree

const Config = preload("res://scripts/mr5b_infra_config.gd")
const QueueRule = preload("res://scripts/mr5b_infra_queue.gd")
const Infra = preload("res://scripts/mr5b_infra.gd")
const Plan = preload("res://scripts/mr5b_infra_plan.gd")
const Finance = preload("res://scripts/finance_system.gd")
const Demand = preload("res://scripts/purpose_order_demand.gd")
const Book = preload("res://scripts/purpose_order_book.gd")

const EXPECTED_8: Array[String] = [
    "PR001", "PR016", "PR073", "PR053", "PR052", "PR003", "PR022", "PR042",
]
const EXTRA_10: Array[String] = [
    "PR006", "PR008", "PR019", "PR054", "PR055", "PR067", "PR074", "PR082", "PR083", "PR084",
]
const EXPECTED_18: Array[String] = [
    "PR001", "PR016", "PR073", "PR053", "PR052", "PR003", "PR022", "PR042",
    "PR006", "PR008", "PR019", "PR054", "PR055", "PR067", "PR074", "PR082", "PR083", "PR084",
]
const EXPECTED_18_SHA256 := ""


func _init() -> void:
    call_deferred("run")


class MockWorld:
    var day := 119
    var cities := {"RE0001": {}, "RE0002": {}, "RE0003": {}}
    var city_private := {"RE0001": 1000.0, "RE0002": 1000.0, "RE0003": 1000.0}
    var city_public := {"RE0001": 0.0, "RE0002": 0.0, "RE0003": 0.0}

    func get_market_external_stock(_c: String, _p: String) -> Dictionary:
        return {"registered": true, "purchase_limit": 50}


class MockPurpose:
    func eligible(_c: String, _p: String, _r: String) -> bool:
        return true


class MockCore:
    var _purpose_book := {"open": {}}
    var _regional_offers := {}
    var _purpose := MockPurpose.new()


class MockMarket:
    var w := MockWorld.new()
    var core := MockCore.new()


func _load_products_from_csv() -> Dictionary:
    var out := {}
    var f := FileAccess.open("res://data/economy_v1/products.csv", FileAccess.READ)
    assert(f != null)
    var header := f.get_csv_line()
    var id_idx := header.find("product_id")
    var sz_idx := header.find("carry_size")
    assert(id_idx >= 0 and sz_idx >= 0)
    while f.get_position() < f.get_length():
        var row := f.get_csv_line()
        if row.size() <= max(id_idx, sz_idx):
            continue
        out[row[id_idx]] = {"size": int(row[sz_idx])}
    return out


func _write_temp(name: String, content: String) -> String:
    var p := "user://5e_test_" + name
    var f := FileAccess.open(p, FileAccess.WRITE)
    assert(f != null, p)
    f.store_string(content)
    f.close()
    return p


func _csv_text(ids: Array, header := "pid") -> String:
    var lines := [header]
    for id in ids:
        lines.append(str(id))
    return "\n".join(lines) + "\n"


func _test_flags() -> void:
    var empty := PackedStringArray([])
    assert(Config.goods_mode(empty, "infra8", "i7", "dispatch") == "goods8")
    assert(Config.goods_mode(empty, "infra8", "i7", "arrival") == "goods8")
    assert(Config.goods_mode(empty, "infra8", "i6", "arrival") == "goods8")
    assert(Config.goods_mode(empty, "legacy", "i2", "arrival") == "goods8")
    assert(Config.goods_mode(empty, "adjacent8", "i2", "arrival") == "goods8")
    assert(Config.goods_mode(PackedStringArray(["--mr5b2e1a5e=goods18"]), "infra8", "i7", "dispatch") == "goods18")

    var bad := [
        [PackedStringArray(["--mr5b2e1a5e"]), "infra8", "i7", "dispatch"],
        [PackedStringArray(["--mr5b2e1a5e="]), "infra8", "i7", "dispatch"],
        [PackedStringArray(["--mr5b2e1a5e=goods8"]), "infra8", "i7", "dispatch"],
        [PackedStringArray(["--mr5b2e1a5e=goods19"]), "infra8", "i7", "dispatch"],
        [PackedStringArray(["--mr5b2e1a5e=unknown"]), "infra8", "i7", "dispatch"],
        [PackedStringArray(["--mr5b2e1a5e=goods18", "--mr5b2e1a5e=goods18"]), "infra8", "i7", "dispatch"],
        [PackedStringArray(["--mr5b2e1a5e=goods18"]), "legacy", "i7", "dispatch"],
        [PackedStringArray(["--mr5b2e1a5e=goods18"]), "adjacent8", "i7", "dispatch"],
        [PackedStringArray(["--mr5b2e1a5e=goods18"]), "invalid", "i7", "dispatch"],
        [PackedStringArray(["--mr5b2e1a5e=goods18"]), "infra8", "i6", "dispatch"],
        [PackedStringArray(["--mr5b2e1a5e=goods18"]), "infra8", "i8", "dispatch"],
        [PackedStringArray(["--mr5b2e1a5e=goods18"]), "infra8", "i5", "dispatch"],
        [PackedStringArray(["--mr5b2e1a5e=goods18"]), "infra8", "i2", "dispatch"],
        [PackedStringArray(["--mr5b2e1a5e=goods18"]), "infra8", "i7", "arrival"],
    ]
    for item in bad:
        assert(Config.goods_mode(item[0], item[1], item[2], item[3]) == "invalid", str(item))


func _test_csv_validation(products: Dictionary) -> void:
    var g8 := Config.goods(products, Config.goods_path("goods8"), Config.expected_ids("goods8"))
    var g18 := Config.goods(products, Config.goods_path("goods18"), Config.expected_ids("goods18"))
    assert(g8.keys() == EXPECTED_8, str(g8.keys()))
    assert(g18.keys() == EXPECTED_18, str(g18.keys()))
    assert(g8.size() == 8 and g18.size() == 18)
    for pid in EXPECTED_18:
        assert(g18[pid] is int and g18[pid] >= 1 and g18[pid] <= 10)
    var sha18 := Config.file_sha256(Config.PATH_18)
    assert(sha18.length() == 64)

    # Missing file
    assert(Config.goods(products, "user://does_not_exist_5e.csv", EXPECTED_18).is_empty())
    # Empty file
    assert(Config.goods(products, _write_temp("empty.csv", ""), EXPECTED_18).is_empty())
    # Header-only
    assert(Config.goods(products, _write_temp("hdr_only.csv", "pid\n"), EXPECTED_18).is_empty())
    # Wrong header
    assert(Config.goods(products, _write_temp("bad_hdr.csv", _csv_text(EXPECTED_18, "product_id")), EXPECTED_18).is_empty())
    # Extra column
    assert(Config.goods(products, _write_temp("extra_col.csv", "pid,note\nPR001,x\n"), []).is_empty())
    # Duplicate row
    var dup_ids := EXPECTED_18.duplicate()
    dup_ids[17] = "PR001"
    assert(Config.goods(products, _write_temp("dup.csv", _csv_text(dup_ids)), EXPECTED_18).is_empty())
    # Unknown ID
    var unk_ids := EXPECTED_18.duplicate()
    unk_ids[17] = "PR999"
    assert(Config.goods(products, _write_temp("unk.csv", _csv_text(unk_ids)), EXPECTED_18).is_empty())
    # Same count (18), swapped item
    var swap_ids := EXPECTED_18.duplicate()
    swap_ids[1] = "PR002"
    assert(Config.goods(products, _write_temp("swap.csv", _csv_text(swap_ids)), EXPECTED_18).is_empty())
    # Same 18 items, wrong order
    var ord_ids := EXPECTED_18.duplicate()
    var tmp: String = ord_ids[8]
    ord_ids[8] = ord_ids[9]
    ord_ids[9] = tmp
    assert(Config.goods(products, _write_temp("order.csv", _csv_text(ord_ids)), EXPECTED_18).is_empty())
    # Short (17 rows)
    var short_ids := EXPECTED_18.slice(0, 17)
    assert(Config.goods(products, _write_temp("short.csv", _csv_text(short_ids)), EXPECTED_18).is_empty())
    # Extra (19 rows)
    var extra_ids := EXPECTED_18.duplicate()
    extra_ids.append("PR002")
    assert(Config.goods(products, _write_temp("extra.csv", _csv_text(extra_ids)), EXPECTED_18).is_empty())
    # Extra blank line in middle
    var blank_txt := "pid\nPR001\n\nPR016\n"
    assert(Config.goods(products, _write_temp("blank.csv", blank_txt), []).is_empty())
    # Invalid carry sizes (0, 11, float, string)
    for bad_sz in [0, 11, 4.5, "4"]:
        var bad_prods := products.duplicate(true)
        bad_prods["PR006"]["size"] = bad_sz
        assert(Config.goods(bad_prods, Config.PATH_18, EXPECTED_18).is_empty(), str(bad_sz))


func _add_pair(m: MockMarket, buy_id: int, sell_id: int, pid: String, src: String, dest: String, qty: int, ask: float, bid: float) -> void:
    var bkey := Book.key(dest, "household", pid, "buy")
    var skey := Book.key(src, "free", pid, "sell")
    m.core._purpose_book.open[bkey] = {
        "id": buy_id, "city": dest, "purpose": "household", "pid": pid, "side": "buy",
        "open_qty": qty, "updated": 119, "issued": 119, "payer": Demand.account(dest, "household"),
    }
    m.core._regional_offers[bkey] = {"order_id": buy_id, "day": 119, "quantity": qty, "price": bid}
    m.core._purpose_book.open[skey] = {
        "id": sell_id, "city": src, "purpose": "free", "pid": pid, "side": "sell",
        "open_qty": qty, "updated": 119, "issued": 119, "payer": Finance.private_account(src),
    }
    m.core._regional_offers[skey] = {"order_id": sell_id, "day": 119, "quantity": qty, "price": ask}


func _test_all_10_extra_and_out_of_scope(products: Dictionary) -> void:
    var g8 := Config.goods(products, Config.PATH_8, EXPECTED_8)
    var g18 := Config.goods(products, Config.PATH_18, EXPECTED_18)
    var roads := {"RT01": {"a": "RE0001", "b": "RE0002", "days": 2, "rank2": 10}}

    # Every one of the 10 newly added goods: excluded in E8, shipped in E18
    for i in EXTRA_10.size():
        var pid: String = EXTRA_10[i]
        var m := MockMarket.new()
        _add_pair(m, 100 + i * 2, 101 + i * 2, pid, "RE0001", "RE0002", 1, 5.0, 20.0)
        var p8 := Plan.new()
        p8.refresh(roads, [])
        var l8 := Plan.charge_origin(Plan.new_origin_ledger(), roads, [], 4, 120)
        l8.keys["RT01|RE0001"] = {"bal": 160, "open_day": 120}
        var r8 := p8.plan(m, g8, {}, {}, {}, {}, 16, true, l8)
        assert(r8.orders.is_empty(), "E8 must exclude " + pid)
        var p18 := Plan.new()
        p18.refresh(roads, [])
        var l18 := Plan.charge_origin(Plan.new_origin_ledger(), roads, [], 4, 120)
        l18.keys["RT01|RE0001"] = {"bal": 160, "open_day": 120}
        var r18 := p18.plan(m, g18, {}, {}, {}, {}, 16, true, l18)
        assert(r18.orders.size() == 1 and r18.orders[0].pid == pid and r18.orders[0].size == g18[pid], "E18 must ship " + pid)

    # Out-of-scope general goods (non-18) must stay excluded even in E18
    for out_pid in ["PR002", "PR010", "PR017", "PR056", "PR075"]:
        assert(not g18.has(out_pid))
        var m2 := MockMarket.new()
        _add_pair(m2, 900, 901, out_pid, "RE0001", "RE0002", 1, 5.0, 20.0)
        var p := Plan.new()
        p.refresh(roads, [])
        var l := Plan.charge_origin(Plan.new_origin_ledger(), roads, [], 4, 120)
        l.keys["RT01|RE0001"] = {"bal": 160, "open_day": 120}
        var res := p.plan(m2, g18, {}, {}, {}, {}, 16, true, l)
        assert(res.orders.is_empty(), "E18 must exclude general good " + out_pid)


func _test_t1b_contention_origin_max_size_and_dispatch(products: Dictionary) -> void:
    var g18 := Config.goods(products, Config.PATH_18, EXPECTED_18)
    assert(g18["PR073"] == 10 and g18["PR001"] == 8 and g18["PR074"] == 6)
    var roads := {
        "RT01": {"a": "RE0001", "b": "RE0002", "days": 2, "rank2": 5},
        "RT02": {"a": "RE0002", "b": "RE0003", "days": 3, "rank2": 5},
    }
    assert(QueueRule.valid(roads, g18, 4, "i7"))

    # Same origin RE0001, same edge RT01: old PR001 (size=8 -> 128 ticks) vs new PR074 (size=6 -> 96 ticks)
    # Initial balance = 20 * 4 = 20 ticks? Wait: factor=4, rank2=5 -> add=20, cap=max(160,140)=160.
    # Give exactly 160 ticks to RE0001|RT01: only ONE of the two (highest score) fits!
    var m := MockMarket.new()
    _add_pair(m, 1, 2, "PR001", "RE0001", "RE0002", 1, 5.0, 12.0)
    _add_pair(m, 3, 4, "PR074", "RE0001", "RE0002", 1, 5.0, 30.0)
    var l := Plan.charge_origin(Plan.new_origin_ledger(), roads, [], 4, 120)
    l.keys["RT01|RE0001"] = {"bal": 160, "open_day": 120}
    l.keys["RT01|RE0002"] = {"bal": 160, "open_day": 120}
    var p := Plan.new()
    p.refresh(roads, [])
    var res := p.plan(m, g18, {}, {}, {}, {}, 16, true, l)
    assert(res.orders.size() == 1 and res.orders[0].pid == "PR074", str(res.orders))
    assert(Plan.consume_origin(l, "RT01", "RE0001", 6 * 16))
    assert(Plan.settle_origin(l, "RT01", "RE0001") == 64)
    # Different origin RE0002 on same edge RT01 still has untouched 160 ticks
    assert(Plan.settle_origin(l, "RT01", "RE0002") == 160)

    # Max size PR073 (size=10 -> 160 ticks) fits in cap=160; blockade freezes; dispatch payment pays once at ship
    var l2 := Plan.charge_origin(Plan.new_origin_ledger(), roads, [], 4, 120)
    l2.keys["RT01|RE0001"] = {"bal": 160, "open_day": 120}
    assert(Plan.consume_origin(l2, "RT01", "RE0001", g18["PR073"] * 16))
    assert(Plan.settle_origin(l2, "RT01", "RE0001") == 0)
    # Blockade freezes RT01 balance at 0
    l2 = Plan.charge_origin(l2, roads, ["RT01"], 4, 121)
    assert(Plan.settle_origin(l2, "RT01", "RE0001") == 0)
    # Resume adds factor*rank2 = 20
    l2 = Plan.charge_origin(l2, roads, [], 4, 122)
    assert(Plan.settle_origin(l2, "RT01", "RE0001") == 20)

    # Multi-hop relay with newly added PR074: dispatch payment at ship, zero reserved_goods, no double pay on delivery
    var ord: Dictionary = res.orders[0].duplicate(true)
    ord["path"] = {"days": 5, "root_days": sqrt(5.0), "edges": ["RT01", "RT02"], "cities": ["RE0001", "RE0002", "RE0003"], "lengths": [2, 3]}
    ord["dest"] = "RE0003"
    ord["fee"] = 0.05 * ord.size * sqrt(5.0)
    ord["payer"] = Demand.account("RE0003", "household")
    var ship_ev := {"day": 120, "jobs": [], "edges": [], "resumed": [], "delayed": {}}
    var pending := {}
    var legs := []
    assert(Infra.issue([ord], 1, ship_ev, pending, legs, true))
    assert(pending.size() == 1 and pending["1"].payment_mode == "dispatch" and pending["1"].reserved_goods == 0.0)
    var ship_goods_legs := 0
    for leg in legs:
        if leg[3] == "infra_goods_dispatch":
            ship_goods_legs += 1
            assert(leg[0] == ord.payer and leg[1] == Finance.private_account("RE0001") and is_equal_approx(leg[2], ord.ask))
    assert(ship_goods_legs == 1)
    # Intermediate hop1 -> waiting (no goods payment/refund)
    var hop1_ev := {"day": 122, "jobs": [], "edges": [], "resumed": [], "delayed": {}}
    var hop1_legs := []
    Infra.unload(pending, hop1_ev, hop1_legs, true)
    assert(pending["1"].state == "waiting")
    for leg in hop1_legs:
        assert(leg[3] != "infra_goods" and leg[3] != "infra_goods_dispatch")
    # Resume after 7-day wait -> preservation check
    var resume_ev := {"day": 129, "jobs": [], "edges": [], "resumed": [], "delayed": {}, "origin_ledger": l2, "origin_used": {}}
    var inf := Infra.new()
    inf.origin_mode = true
    inf.unit_ticks = 16
    inf.preserve = true
    var held := inf.resume_waiting(pending, resume_ev)
    assert(held.has("RT02|RE0001"))
    # Force enter hop2 and deliver -> ZERO goods legs
    Infra.enter(pending["1"], 130)
    var del_ev := {"day": 133, "jobs": [], "edges": [], "resumed": [], "delayed": {}}
    var del_legs := []
    Infra.unload(pending, del_ev, del_legs, true)
    assert(pending["1"].state == "delivered")
    for leg in del_legs:
        assert(leg[3] != "infra_goods" and leg[3] != "infra_goods_dispatch")


func run() -> void:
    var products := _load_products_from_csv()
    _test_flags()
    _test_csv_validation(products)
    _test_all_10_extra_and_out_of_scope(products)
    _test_t1b_contention_origin_max_size_and_dispatch(products)
    print("5e UNIT PASS (flags + CSV validation + 10 extra + out-of-scope + contention + max-size + blockade + 7d preserve + dispatch)")
    quit()
