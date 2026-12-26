extends SceneTree

const Rule = preload("res://scripts/mr5b_infra_queue.gd")
const Infra = preload("res://scripts/mr5b_infra.gd")
const Plan = preload("res://scripts/mr5b_infra_plan.gd")


class DummyMarket:
    var day := 119
    var cities := {"A": {}, "B": {}, "C": {}, "D": {}}
    var city_private := {"A": 1000.0, "B": 1000.0, "C": 1000.0, "D": 1000.0}
    var limit := 100

    func get_market_external_stock(_c, _p):
        return {"registered": true, "purchase_limit": limit}

    func eligible(_c, _p, _role):
        return true


func test_flags_and_units() -> void:
    var flag := Rule.FLAG + "="
    assert(Rule.mode([], "legacy") == "i2")
    assert(Rule.mode([], "infra8") == "i2")
    for mode in ["i2", "i3", "i4", "i5", "i6", "i7", "i8"]:
        assert(Rule.mode([flag + mode], "infra8") == mode)
        assert(Rule.mode([flag + mode, flag + mode], "infra8") == "invalid")
        for other in ["legacy", "adjacent8"]:
            assert(Rule.mode([flag + mode], other) == "invalid")
    assert(Rule.mode([flag + "i6", flag + "i7"], "infra8") == "invalid")
    for bad in [Rule.FLAG, flag, flag + "i9", flag + "i6=1", flag + "I6"]:
        assert(Rule.mode([bad], "infra8") == "invalid")

    assert(Rule.is_origin("i6") and Rule.is_origin("i7") and Rule.is_origin("i8"))
    assert(not Rule.is_origin("i5") and not Rule.is_origin("i2"))
    assert(Rule.unit_ticks("i5") == 8 and Rule.unit_ticks("i6") == 16 and Rule.unit_ticks("i7") == 16 and Rule.unit_ticks("i8") == 16)
    assert(Rule.min_cap("i5") == 80 and Rule.min_cap("i6") == 160)
    assert(Rule.multiplier("i2") == 1 and Rule.multiplier("i3") == 2 and Rule.multiplier("i4") == 1 and Rule.multiplier("i5") == 2)
    assert(Rule.multiplier("i8") == 1 and Rule.multiplier("i6") == 2 and Rule.multiplier("i7") == 4)
    assert(Rule.preserve_enabled("i6") and Rule.preserve_enabled("i7") and Rule.preserve_enabled("i8"))
    assert(not Rule.preserve_enabled("i2") and not Rule.preserve_enabled("i3"))

    var roads := {"x": {"rank2": 5}}
    assert(Rule.valid(roads, {"p": 5}, 1, "i8"))
    assert(not Rule.valid(roads, {"bad": 16}, 1, "i8"))  # 16*16=256 > max(160, 7*5=35)


func test_shared_vs_origin_8_2_0_vs_8_2_8() -> void:
    # Exact spec scenario: initial balance = 10 size units per key.
    # Requests sequentially in order: A needs 8, A needs 5, B needs 8 (size=1 individual cargo units).
    var reqs := [["A", 8], ["A", 5], ["B", 8]]

    # Shared road (8-tick, bal = 80 ticks) -> 8, 2, 0
    var shared_bal := {"x": 80}
    var shared_got := []
    for req in reqs:
        var got := 0
        for _i in req[1]:
            if shared_bal.x >= 8:
                shared_bal.x -= 8
                got += 1
        shared_got.append(got)
    assert(shared_got == [8, 2, 0] and shared_bal.x == 0)

    # Origin-keyed (16-tick, bal = 160 ticks per origin) -> 8, 2, 8
    var ledger := Plan.new_origin_ledger()
    var roads := {"x": {"rank2": 5}}
    ledger = Plan.charge_origin(ledger, roads, [], 2, 1)
    ledger.keys["x|A"] = {"bal": 160, "open_day": 1}
    ledger.keys["x|B"] = {"bal": 160, "open_day": 1}
    var origin_got := []
    for req in reqs:
        var got := 0
        for _i in req[1]:
            if Plan.consume_origin(ledger, "x", req[0], 16):
                got += 1
        origin_got.append(got)
    assert(origin_got == [8, 2, 8])
    assert(Plan.settle_origin(ledger, "x", "A") == 0 and Plan.settle_origin(ledger, "x", "B") == 32)

    # Shared buyer order remaining & shared buyer cash across different origins (NO double spend!)
    var p_ab := {"days": 1, "edges": ["x"], "cities": ["A", "C"], "lengths": [1], "root_days": 1.0}
    var p_bb := {"days": 1, "edges": ["x"], "cities": ["B", "C"], "lengths": [1], "root_days": 1.0}
    var shared_opts := [
        {"buy": "b_shared", "sell": "sA", "src": "A", "dest": "C", "purpose": "household", "buy_id": 1, "sell_id": 1, "pid": "P1", "payer": "pC", "size": 1, "path": p_ab, "ask": 5.0, "fee": 0.0, "bid": 10.0, "need": 3, "score": 2.0},
        {"buy": "b_shared", "sell": "sB", "src": "B", "dest": "C", "purpose": "household", "buy_id": 1, "sell_id": 2, "pid": "P1", "payer": "pC", "size": 1, "path": p_bb, "ask": 5.0, "fee": 0.0, "bid": 10.0, "need": 3, "score": 1.0},
    ]
    var cap_sh := {"x|A": 160, "x|B": 160}
    var left_sh := {"b_shared": 3, "sA": 10, "sB": 10}
    var cash_sh := {"pC": 10.0}  # only enough for 2 units total!
    var picked_sh := Plan.allocate(shared_opts, cap_sh, left_sh, cash_sh, 16, true)
    var total_q := 0
    for o in picked_sh:
        total_q += o.quantity
    assert(total_q == 2 and left_sh.b_shared == 1 and absf(cash_sh.pC) < 1e-9)


func test_reference_simulation_lazy_ledger() -> void:
    # Exact day-by-day naive reference vs lazy origin ledger across odd rank2, cap, rank up/down,
    # rank change while blocked, long unused period before first materialization, and same-day calls.
    for mode in ["i6", "i7", "i8"]:
        var factor := Rule.multiplier(mode)
        var ledger := Plan.new_origin_ledger()
        var ref_bal := {"A": 0, "B": 0, "C": 0}
        var roads := {"x": {"rank2": 5}}  # odd rank sum!
        for day in range(1, 35):
            var closed := []
            if day == 6:
                roads.x.rank2 = 11  # rank UP while open
            elif day == 10:
                closed = ["x"]
                roads.x.rank2 = 30  # rank UP while blocked (NO add, NO clamp!)
            elif day == 11:
                closed = ["x"]
                roads.x.rank2 = 3   # rank DOWN while blocked (NO clamp yet!)
            elif day == 12:
                closed = []         # reopen -> clamp with new cap max(160, 7*3*factor)
            elif day == 18:
                roads.x.rank2 = 15  # rank UP after long unused period for C
            elif day == 22:
                closed = ["x"]
            elif day == 23:
                closed = []
                roads.x.rank2 = 7   # odd rank2 again

            var add: int = factor * int(roads.x.rank2)
            var cap: int = maxi(160, 7 * add)
            if closed.is_empty():
                for origin in ref_bal:
                    ref_bal[origin] = mini(cap, ref_bal[origin] + add)

            ledger = Plan.charge_origin(ledger, roads, closed, factor, day)
            # Same-day repeat call MUST NOT double-add!
            var ledger2 := Plan.charge_origin(ledger, roads, closed, factor, day)
            assert(ledger2 == ledger)

            # Consume on specific days & origins
            if day == 4:
                assert(Plan.consume_origin(ledger, "x", "A", 16))
                ref_bal.A -= 16
            if day == 8:
                assert(Plan.consume_origin(ledger, "x", "B", 32))
                ref_bal.B -= 32
            if day == 9:
                # Pump A near cap then test blocked rank-down does NOT clamp on day 11
                assert(Plan.settle_origin(ledger, "x", "A") == ref_bal.A)
            if day == 20:
                # C was unused for 20 days -> must match exact accumulated reference balance
                assert(not ledger.keys.has("x|C"))
                assert(Plan.settle_origin(ledger, "x", "C") == ref_bal.C)
                assert(Plan.consume_origin(ledger, "x", "C", 48))
                ref_bal.C -= 48

            # Every origin must match naive reference identically
            for origin in ref_bal:
                assert(Plan.settle_origin(ledger, "x", origin) == ref_bal[origin],
                    "Mismatch mode=%s day=%d origin=%s got=%d exp=%d" % [
                        mode, day, origin, Plan.settle_origin(ledger, "x", origin), ref_bal[origin]])
            # Unused origin must NOT be materialized in ledger.keys!
            if day < 20:
                assert(not ledger.keys.has("x|C"))


func test_wait_boundary_6_7_8_and_other_origin_pass() -> void:
    var b := Infra.new()
    b.origin_mode = true
    b.unit_ticks = 16
    b.preserve = true
    b.daily_factor = 2
    b.origin_ledger = Plan.new_origin_ledger()
    var roads := {"x": {"rank2": 5}}
    var ledger := Plan.charge_origin(b.origin_ledger, roads, [], 2, 10)  # each key = 10
    # Give A enough for small (size 1 = 16) only on day 11 after charge (+10 = 20), NOT big (size 2 = 32)
    ledger.keys["x|A"] = {"bal": 20, "open_day": 1}
    ledger.keys["x|B"] = {"bal": 100, "open_day": 1}
    var make_j := func(id: int, src: String, size: int, wait_since: int) -> Dictionary:
        return {
            "contract": id, "job_id": id, "src": src, "dest": "C", "pid": "P1", "sell": src + "/free/P1/sell",
            "state": "waiting", "size": size, "wait_since": wait_since, "index": 1, "elapsed": 1, "eta": 20,
            "path": {"edges": ["y", "x"], "cities": [src, "M", "C"], "days": 2, "lengths": [1, 1]},
        }
    # Day 16 (wait = 6 days < 7): A's big blocked, A's small CAN pass, NO hold!
    var q6 := {"1": make_j.call(1, "A", 2, 10), "2": make_j.call(2, "A", 1, 10), "3": make_j.call(3, "B", 1, 10)}
    var e6 := {"day": 16, "origin_ledger": ledger.duplicate(true), "origin_used": {}, "delayed": {}, "resumed": []}
    var h6 := b.resume_waiting(q6, e6)
    assert(h6.is_empty() and e6.resumed == [2, 3])
    assert(q6["1"].src == "A" and q6["3"].src == "B")  # origin immutable!

    # Day 17 (wait = 7 days >= 7): A's big triggers hold ONLY for x|A; A's small blocked; B's small PASSES!
    var q7 := {"1": make_j.call(1, "A", 2, 10), "2": make_j.call(2, "A", 1, 10), "3": make_j.call(3, "B", 1, 10)}
    var e7 := {"day": 17, "origin_ledger": ledger.duplicate(true), "origin_used": {}, "delayed": {}, "resumed": []}
    var h7 := b.resume_waiting(q7, e7)
    assert(h7 == {"x|A": true} and e7.resumed == [3] and e7.delayed.has("1") and e7.delayed.has("2"))
    assert(e7.origin_used.get("x|A", 0) == 0 and e7.origin_used.get("x|B", 0) == 16)

    # Day 18 (wait = 8 days >= 7, still held for A; blockade blocks BOTH A and B)
    b.closed_edges = ["x"]
    var q8 := {"1": make_j.call(1, "A", 2, 10), "3": make_j.call(3, "B", 1, 10)}
    var e8 := {"day": 18, "origin_ledger": ledger.duplicate(true), "origin_used": {}, "delayed": {}, "resumed": []}
    var h8 := b.resume_waiting(q8, e8)
    assert(h8.is_empty() and e8.resumed.is_empty() and e8.delayed.size() == 2)
    b.closed_edges = []

    # Missing/mutated origin src rejected by _valid_origin_pending
    var bad_pending := {"1": make_j.call(1, "M", 1, 10)}  # src mutated to relay city M != cities.front() (A)!
    bad_pending["1"].path.cities = ["A", "M", "C"]
    assert(not b._valid_origin_pending(bad_pending))
    var empty_src := {"1": make_j.call(1, "", 1, 10)}
    assert(not b._valid_origin_pending(empty_src))

    # _build_origin_ticks validates exact balance equation & blockade freeze
    var prev_l := Plan.charge_origin(Plan.new_origin_ledger(), roads, [], 2, 10)  # 10
    prev_l.keys["x|A"] = {"bal": 10, "open_day": 1}
    var next_l := Plan.charge_origin(prev_l, roads, ["x"], 2, 11)  # blocked!
    b.closed_edges = ["x"]
    var ot_blk := b._build_origin_ticks(prev_l, next_l, roads, {})
    assert(ot_blk["x|A"].prev == 10 and ot_blk["x|A"].added == 0 and ot_blk["x|A"].overflow == 0 and ot_blk["x|A"].used == 0 and ot_blk["x|A"].closing == 10)


func test_alternating_rank_bounded_history() -> void:
    # Daily alternating rank2 + blockade/reopen + rank change while blocked + long unused key C
    # + prefix-similar road id ("x" vs "x2") to verify O(1) road state size and exact reference match.
    var factor := Rule.multiplier("i6")
    var ledger := Plan.new_origin_ledger()
    var roads := {"x": {"rank2": 5}, "x2": {"rank2": 7}}
    var ref_x := {"A": 0, "B": 0, "C": 0}
    var ref_x2 := {"A": 0}
    var baseline_road_bytes := -1
    var baseline_road_keys := -1

    for day in range(1, 61):
        # Alternate rank2 on road "x" EVERY open day (5 <-> 13)
        if day % 2 == 0:
            roads.x.rank2 = 13
        else:
            roads.x.rank2 = 5
        var closed := []
        if day in [15, 16, 17, 30]:
            closed = ["x"]
            # Change rank2 while blocked -> MUST NOT clamp balance while blocked!
            if day == 16:
                roads.x.rank2 = 3
        if day == 18:
            roads.x.rank2 = 5

        var add_x := factor * int(roads.x.rank2)
        var cap_x := maxi(160, 7 * add_x)
        var add_x2 := factor * int(roads.x2.rank2)
        var cap_x2 := maxi(160, 7 * add_x2)
        if not "x" in closed:
            for origin in ref_x:
                ref_x[origin] = mini(cap_x, ref_x[origin] + add_x)
        for origin in ref_x2:
            ref_x2[origin] = mini(cap_x2, ref_x2[origin] + add_x2)

        ledger = Plan.charge_origin(ledger, roads, closed, factor, day)

        # Verify bounded O(1) road state (constant key count and serialized byte size)
        if day == 1:
            baseline_road_keys = ledger.roads.x.keys().size()
            baseline_road_bytes = var_to_bytes(ledger.roads.x).size()
        assert(ledger.roads.x.keys().size() == baseline_road_keys)
        assert(var_to_bytes(ledger.roads.x).size() == baseline_road_bytes)
        assert(not ledger.roads.x.has("segments"))

        # Materialize x|A and x2|A on day 2, x|B on day 5, leave x|C unused until day 45
        if day == 2:
            assert(Plan.consume_origin(ledger, "x", "A", 16))
            ref_x.A -= 16
            assert(Plan.consume_origin(ledger, "x2", "A", 16))
            ref_x2.A -= 16
        if day == 5:
            assert(Plan.consume_origin(ledger, "x", "B", 16))
            ref_x.B -= 16
        if day < 45:
            assert(not ledger.keys.has("x|C"))
        if day == 45:
            assert(Plan.settle_origin(ledger, "x", "C") == ref_x.C)
            assert(Plan.consume_origin(ledger, "x", "C", 32))
            ref_x.C -= 32

        for origin in ref_x:
            assert(Plan.settle_origin(ledger, "x", origin) == ref_x[origin],
                "Alt mismatch day=%d origin=%s got=%d exp=%d" % [
                    day, origin, Plan.settle_origin(ledger, "x", origin), ref_x[origin]])
        assert(Plan.settle_origin(ledger, "x2", "A") == ref_x2.A)


func _initialize() -> void:
    test_flags_and_units()
    test_shared_vs_origin_8_2_0_vs_8_2_8()
    test_reference_simulation_lazy_ledger()
    test_alternating_rank_bounded_history()
    test_wait_boundary_6_7_8_and_other_origin_pass()
    print("5d2 UNIT PASS")
    quit()
