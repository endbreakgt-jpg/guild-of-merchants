extends SceneTree

const Ledger = preload("res://scripts/m2_owned_freight.gd")
const EPS := 1e-7

var _failures := []


func _eq(cond: bool, msg: String) -> void:
    if not cond:
        _failures.append(msg)
        printerr("FAIL: " + msg)


func _base_config() -> Dictionary:
    return {
        "day": 5,
        "locations": ["RE0017", "RE0016"],
        "routes": [
            {"from": "RE0017", "to": "RE0016", "days": 2},
            {"from": "RE0016", "to": "RE0017", "days": 2},
        ],
        "products": {
            "PR036": {"size": 3},
            "PR020": {"size": 3},
        },
        "owners": {"A": 10.0},
        "carriers": {
            "X": {"cash": 0.0, "capacity": 12, "external_load": 0},
            "Y": {"cash": 0.0, "capacity": 12, "external_load": 0},
            "Z": {"cash": 0.0, "capacity": 12, "external_load": 0},
        },
        "lots": [
            {
                "lot_id": "LOT-FE-1",
                "owner": "A",
                "pid": "PR036",
                "qty": 4,
                "cost_total": 168.0,
                "paid_freight": 0.0,
                "location": "RE0017",
                "origin": "RE0017",
                "port": "RE0017",
                "destination": "RE0016",
                "available_day": 5,
            }
        ],
    }


func _test_a01_and_u1() -> void:
    var l = Ledger.new()
    _eq(not l.is_configured(), "A-01 pre-init configured must be false")
    var cfg := _base_config()
    var r := l.configure(cfg)
    _eq(r.ok and int(r.version) == 0, "A-01 configure ok")

    # Mutate caller config after init; internal state must not change.
    cfg["owners"]["A"] = 9999.0
    cfg["lots"][0]["qty"] = 99
    _eq(absf(l.get_owner_cash("A") - 10.0) <= EPS, "A-01 caller config mutation isolation")
    _eq(l.get_sellable_qty("A", "RE0017", "PR036") == 4, "A-01 caller lot mutation isolation")

    # Re-init must be rejected.
    _eq(not l.configure(_base_config()).ok, "A-01 re-init rejected")

    # Repeated read & external mutation of returned dictionaries must not change internal state/next IDs.
    var s0: Dictionary = l.get_state_view()
    var loc0: Dictionary = l.get_location_summary("PR036")
    _eq(int(loc0.total_qty) == 4 and absf(float(loc0.total_cost) - 168.0) <= EPS, "A-01 summary qty=4 cost=168")
    s0["owners"]["A"] = 0.0
    s0["items"].clear()
    s0["counters"]["next_item_id"] = 999
    loc0["total_qty"] = 0
    var s1: Dictionary = l.get_state_view()
    _eq(absf(float(s1.owners.A) - 10.0) <= EPS, "A-01 external snapshot tamper isolation")
    _eq(int(s1.counters.next_item_id) == 2 and int(s1.version) == 0, "A-01 reads do not advance version/ids")

    # Reject invalid configs: negative, NaN, INF, wrong types, unknown product, dup lot, self-route, overflow
    var bad_cases := []
    var c_neg := _base_config()
    c_neg["owners"]["A"] = -1.0
    bad_cases.append(["neg_cash", c_neg])

    var c_nan := _base_config()
    c_nan["owners"]["A"] = NAN
    bad_cases.append(["nan_cash", c_nan])

    var c_inf := _base_config()
    c_inf["lots"][0]["cost_total"] = INF
    bad_cases.append(["inf_cost", c_inf])

    var c_ftype := _base_config()
    c_ftype["lots"][0]["qty"] = 4.0
    bad_cases.append(["float_qty", c_ftype])

    var c_btype := _base_config()
    c_btype["products"]["PR036"]["size"] = true
    bad_cases.append(["bool_size", c_btype])

    var c_unk := _base_config()
    c_unk["lots"][0]["pid"] = "PR999"
    bad_cases.append(["unknown_pid", c_unk])

    var c_dup := _base_config()
    c_dup["lots"].append(c_dup["lots"][0].duplicate(true))
    bad_cases.append(["dup_lot", c_dup])

    var c_self := _base_config()
    c_self["lots"][0]["destination"] = "RE0017"
    bad_cases.append(["self_waybill", c_self])

    var c_ovf := _base_config()
    c_ovf["lots"][0]["qty"] = 500000000
    bad_cases.append(["load_overflow", c_ovf])

    var c_acct := _base_config()
    c_acct["carriers"]["A"] = {"cash": 0.0, "capacity": 12}
    bad_cases.append(["owner_carrier_collision", c_acct])

    for pair in bad_cases:
        var bl = Ledger.new()
        var br: Dictionary = bl.configure(pair[1])
        _eq(not br.ok and not bl.is_configured(), "A-01 reject " + String(pair[0]))

    # U1 deposit & split & posting grouping & quote non-mutation
    var d1: Dictionary = l.deposit("op-dep-1", 0, 5, "A", "LOT-FE-1", 2, 5)
    _eq(d1.ok and int(d1.version) == 1, "U1 deposit 2 ok")
    _eq(l.get_sellable_qty("A", "RE0017", "PR036") == 2, "U1 sellable reduced to 2 after deposit 2")
    var q1: Dictionary = l.get_post_quote(String(d1.post_id), 5, "X", 1)
    _eq(q1.ok and int(q1.open_qty) == 2 and int(q1.eligible_qty) == 2 and absf(float(q1.delta_reward) - 4.5) <= EPS and bool(q1.can_accept), "U1 quote 1 unit = 4.5G ok")
    var q2: Dictionary = l.get_post_quote(String(d1.post_id), 4, "X", 1)
    _eq(q2.ok and int(q2.open_qty) == 2 and int(q2.eligible_qty) == 0 and not bool(q2.can_accept), "U1 quote before available_day denied")
    # Deposit remaining 2 with future ready_day=6 -> reuses SAME post_id!
    var d2: Dictionary = l.deposit("op-dep-2", 1, 5, "A", "LOT-FE-1", 2, 6)
    _eq(d2.ok and String(d2.post_id) == String(d1.post_id) and int(d2.version) == 2, "U1 second deposit reuses post_id")
    var q3: Dictionary = l.get_post_quote(String(d1.post_id), 5, "X", 3)
    _eq(q3.ok and int(q3.open_qty) == 4 and int(q3.eligible_qty) == 2 and not bool(q3.can_accept), "U1 quote respects ready_day=6")
    # Wrong owner / over qty / idempotency / op_id conflict / stale version
    _eq(not l.deposit("op-dep-bad1", 2, 5, "B", "LOT-FE-1", 1).ok, "U1 wrong owner rejected")
    _eq(not l.deposit("op-dep-bad2", 2, 5, "A", "LOT-FE-1", 1).ok, "U1 over owner qty rejected")
    var d2_replay: Dictionary = l.deposit("op-dep-2", 1, 5, "A", "LOT-FE-1", 2, 6)
    _eq(d2_replay.ok and bool(d2_replay.replayed) and int(l.get_state_view().version) == 2, "U1 deposit replay idempotent")
    _eq(not l.deposit("op-dep-2", 2, 5, "A", "LOT-FE-1", 1, 6).ok, "U1 op_id conflict rejected")
    _eq(not l.deposit("op-dep-stale", 0, 5, "A", "LOT-FE-1", 1, 5).ok, "U1 stale version rejected")
    _eq(l.get_sellable_qty("A", "RE0017", "PR036") == 0, "U1 sellable=0 after all 4 deposited")
    var loc_end: Dictionary = l.get_location_summary("PR036")
    _eq(int(loc_end.total_qty) == 4 and absf(float(loc_end.total_cost) - 168.0) <= EPS, "U1 conservation qty=4 cost=168")

    # Fault injection does not mutate version/history/next IDs
    var l2 = Ledger.new()
    _eq(l2.configure(_base_config()).ok, "U1 l2 configure")
    var before_f: Dictionary = l2.get_state_view()
    _eq(not l2.deposit("op-f", 0, 5, "A", "LOT-FE-1", 2, 5, "replan_fail").ok, "U1 deposit fault rejected")
    _eq(l2.get_state_view() == before_f, "U1 deposit fault keeps exact state")
    _eq(l2.deposit("op-f", 0, 5, "A", "LOT-FE-1", 2, 5).ok, "U1 deposit retry succeeds once")

    print("A-01 PASS")
    print("U1 PASS")


func _initialize() -> void:
    _test_a01_and_u1()
    if _failures.is_empty():
        print("M2-1 U1 RUNNER PASS")
        quit(0)
    else:
        printerr("M2-1 U1 RUNNER FAIL count=", _failures.size())
        quit(1)
