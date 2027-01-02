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


func _test_b01a() -> void:
    var cfg := _base_config()
    cfg["owners"]["B"] = 100.0
    cfg["lots"].append({
        "lot_id": "LOT-FE-2", "owner": "A", "pid": "PR036", "qty": 2,
        "cost_total": 84.0, "paid_freight": 0.0, "location": "RE0017",
        "origin": "RE0017", "port": "RE0017", "destination": "RE0016", "available_day": 5,
    })
    cfg["lots"].append({
        "lot_id": "LOT-FE-B", "owner": "B", "pid": "PR036", "qty": 1,
        "cost_total": 42.0, "paid_freight": 0.0, "location": "RE0017",
        "origin": "RE0017", "port": "RE0017", "destination": "RE0016", "available_day": 5,
    })
    cfg["lots"].append({
        "lot_id": "LOT-TIN-A", "owner": "A", "pid": "PR020", "qty": 1,
        "cost_total": 48.0, "paid_freight": 0.0, "location": "RE0017",
        "origin": "RE0017", "port": "RE0017", "destination": "RE0016", "available_day": 5,
    })
    cfg["lots"].append({
        "lot_id": "LOT-TIN-REV", "owner": "A", "pid": "PR020", "qty": 1,
        "cost_total": 48.0, "paid_freight": 0.0, "location": "RE0016",
        "origin": "RE0016", "port": "RE0016", "destination": "RE0017", "available_day": 5,
    })
    cfg["carriers"]["W"] = {"cash": 0.0, "capacity": 12, "external_load": 7}
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "B-01a configure")
    var d1: Dictionary = l.deposit("b1a-d1", 0, 5, "A", "LOT-FE-1", 2, 6)
    _eq(d1.ok, "B-01a dep1 2 ready=6")
    # Day 5 (before ready_day=6) must reject accept
    _eq(not l.accept("b1a-early", 1, 5, "X", d1.post_id, 1).ok, "B-01a reject before ready_day")
    var a1: Dictionary = l.accept("b1a-a1", 1, 6, "X", d1.post_id, 1)
    _eq(a1.ok, "B-01a accept 1 on day 6")
    var ct1_before: Dictionary = l.get_state_view().contracts[a1.contract_id]
    # Deposit 2 more of same owner/pid/route/terms -> open=3, reserved=1, existing contract unchanged!
    var d2: Dictionary = l.deposit("b1a-d2", 2, 6, "A", "LOT-FE-2", 2, 6)
    _eq(d2.ok and String(d2.post_id) == String(d1.post_id), "B-01a later deposit merges into same post_id")
    var q: Dictionary = l.get_post_quote(String(d1.post_id), 6)
    _eq(int(q.open_qty) == 3 and int(q.reserved_qty) == 1, "B-01a open=3 reserved=1")
    _eq(l.get_state_view().contracts[a1.contract_id] == ct1_before, "B-01a later deposit does not mutate existing contract")
    # Distinct owner/pid/route must NOT mix into A's iron post_id
    var db: Dictionary = l.deposit("b1a-db", 3, 6, "B", "LOT-FE-B", 1, 6)
    var dt: Dictionary = l.deposit("b1a-dt", 4, 6, "A", "LOT-TIN-A", 1, 6)
    var dr: Dictionary = l.deposit("b1a-dr", 5, 6, "A", "LOT-TIN-REV", 1, 6)
    _eq(db.ok and String(db.post_id) != String(d1.post_id), "B-01a owner B separate post")
    _eq(dt.ok and String(dt.post_id) != String(d1.post_id), "B-01a tin separate post")
    _eq(dr.ok and String(dr.post_id) != String(dt.post_id), "B-01a reverse route separate post")
    # Reject invalid ops: wrong carrier, qty 0, over open qty, dup withdraw/deposit, ext_load 7 + 6 > 12
    _eq(not l.accept("b1a-bad-qty0", 6, 6, "Y", d1.post_id, 0).ok, "B-01a reject qty=0")
    _eq(not l.accept("b1a-over-open", 6, 6, "Y", d1.post_id, 4).ok, "B-01a reject qty>open")
    _eq(not l.accept("b1a-bad-car", 6, 6, "NOPE", d1.post_id, 1).ok, "B-01a reject unknown carrier")
    _eq(not l.accept("b1a-wrong-trip-car", 6, 6, "Y", d1.post_id, 1, a1.trip_id).ok, "B-01a reject wrong carrier on trip")
    _eq(not l.accept("b1a-ext-ovf", 6, 6, "W", d1.post_id, 2).ok, "B-01a reject 7+6>12")
    _eq(not l.deposit("b1a-other-lot", 6, 6, "A", "LOT-FE-B", 1).ok, "B-01a reject taking B's lot")
    _eq(not l.deposit("b1a-dup-take", 6, 6, "B", "LOT-FE-B", 1).ok, "B-01a reject double deposit of B's lot")
    print("B-01a PASS")


func _test_b02() -> void:
    var l = Ledger.new()
    _eq(l.configure(_base_config()).ok, "B-02 configure")
    var d: Dictionary = l.deposit("b2-d", 0, 5, "A", "LOT-FE-1", 4, 5)
    _eq(d.ok, "B-02 deposit 4")
    var ax: Dictionary = l.accept("b2-ax", 1, 5, "X", d.post_id, 1)
    var ay: Dictionary = l.accept("b2-ay", 2, 5, "Y", d.post_id, 1)
    _eq(ax.ok and absf(float(ax.delta_reward) - 4.5) <= EPS, "B-02 X accept 1 = 4.5")
    _eq(ay.ok and absf(float(ay.delta_reward) - 4.5) <= EPS, "B-02 Y accept 1 = 4.5")
    _eq(absf(l.get_owner_cash("A") - 1.0) <= EPS and absf(l.get_escrow_total() - 9.0) <= EPS, "B-02 A=1 escrow=9")
    var q0: Dictionary = l.get_post_quote(String(d.post_id), 5)
    _eq(int(q0.open_qty) == 2 and int(q0.reserved_qty) == 2, "B-02 port 4 (res=2 open=2)")
    # Z fails due to insufficient cash (1.0 < 4.5); state untouched
    var snap_pre_z: Dictionary = l.get_state_view()
    var az: Dictionary = l.accept("b2-az", 3, 5, "Z", d.post_id, 1)
    _eq(not az.ok and String(az.reason) == "insufficient_owner_cash", "B-02 Z rejected cash")
    _eq(l.get_state_view() == snap_pre_z, "B-02 Z rejection keeps exact state")
    # Deliver X and Y; undeparted/unaccepted earn 0
    _eq(l.depart("b2-dx", 3, 5, "X", ax.trip_id).ok, "B-02 X depart")
    _eq(l.depart("b2-dy", 4, 5, "Y", ay.trip_id).ok, "B-02 Y depart")
    _eq(l.deliver("b2-lx", 5, 7, "X", ax.contract_id, "RE0016").ok, "B-02 X deliver")
    _eq(l.deliver("b2-ly", 6, 7, "Y", ay.contract_id, "RE0016").ok, "B-02 Y deliver")
    _eq(absf(l.get_owner_cash("A") - 1.0) <= EPS, "B-02 end A=1")
    _eq(absf(l.get_carrier_cash("X") - 4.5) <= EPS and absf(l.get_carrier_cash("Y") - 4.5) <= EPS and absf(l.get_carrier_cash("Z")) <= EPS, "B-02 end X=Y=4.5 Z=0")
    _eq(absf(l.get_escrow_total()) <= EPS, "B-02 end escrow=0")
    _eq(l.get_sellable_qty("A", "RE0016", "PR036") == 2, "B-02 end dest=2")
    var loc: Dictionary = l.get_location_summary("PR036")
    _eq(int(loc.by_state.get("port_open", 0)) == 2 and int(loc.by_state.get("delivered", 0)) == 2, "B-02 end port=2 dest=2")
    print("B-02 PASS")


func _test_b02a() -> void:
    # Same post, same carrier, same trip: 1+1 = 4.5 + 1.5 = 6.0
    var l = Ledger.new()
    _eq(l.configure(_base_config()).ok, "B-02a configure")
    var d: Dictionary = l.deposit("b2a-d", 0, 5, "A", "LOT-FE-1", 4, 5)
    var a1: Dictionary = l.accept("b2a-a1", 1, 5, "X", d.post_id, 1)
    _eq(a1.ok and absf(float(a1.delta_reward) - 4.5) <= EPS, "B-02a first 1 = 4.5")
    var a2: Dictionary = l.accept("b2a-a2", 2, 5, "X", d.post_id, 1, a1.trip_id)
    _eq(a2.ok and String(a2.contract_id) == String(a1.contract_id) and absf(float(a2.delta_reward) - 1.5) <= EPS and absf(float(a2.total_reward) - 6.0) <= EPS, "B-02a second 1 on same trip = +1.5 total 6.0")
    # Busy carrier cannot open a second trip
    _eq(not l.accept("b2a-dup-trip", 3, 5, "X", d.post_id, 1).ok, "B-02a reject second active trip for X")
    # Over capacity on same trip (6 + 9 = 15 > 12)
    _eq(not l.accept("b2a-ovf", 3, 5, "X", d.post_id, 3, a1.trip_id).ok, "B-02a reject overload on same trip")
    # Depart and reject post-departure add
    _eq(l.depart("b2a-dep", 3, 5, "X", a1.trip_id).ok, "B-02a depart")
    _eq(not l.accept("b2a-post-dep", 4, 5, "X", d.post_id, 1, a1.trip_id).ok, "B-02a reject add after depart")

    # Different posts on same trip: each 1 unit -> 4.5 + 4.5 = 9.0, load=6, delivering 1 does NOT release the other
    var cfg2 := _base_config()
    cfg2["lots"].append({
        "lot_id": "LOT-TIN-1", "owner": "A", "pid": "PR020", "qty": 1,
        "cost_total": 48.0, "paid_freight": 0.0, "location": "RE0017",
        "origin": "RE0017", "port": "RE0017", "destination": "RE0016", "available_day": 5,
    })
    var l2 = Ledger.new()
    _eq(l2.configure(cfg2).ok, "B-02a l2 configure")
    var df: Dictionary = l2.deposit("m-df", 0, 5, "A", "LOT-FE-1", 4, 5)
    var dt: Dictionary = l2.deposit("m-dt", 1, 5, "A", "LOT-TIN-1", 1, 5)
    var c1: Dictionary = l2.accept("m-c1", 2, 5, "X", df.post_id, 1)
    var c2: Dictionary = l2.accept("m-c2", 3, 5, "X", dt.post_id, 1, c1.trip_id)
    _eq(c1.ok and c2.ok and String(c1.contract_id) != String(c2.contract_id), "B-02a distinct posts create distinct contracts")
    _eq(absf(l2.get_escrow_total() - 9.0) <= EPS and absf(l2.get_owner_cash("A") - 1.0) <= EPS, "B-02a distinct posts escrow=9.0")
    var q_cap: Dictionary = l2.get_post_quote(String(df.post_id), 5, "X", 1, c1.trip_id)
    _eq(int(q_cap.carrier_remaining_capacity) == 6, "B-02a used load=6 remaining=6")
    _eq(l2.depart("m-dep", 4, 5, "X", c1.trip_id).ok, "B-02a l2 depart")
    var del1: Dictionary = l2.deliver("m-del1", 5, 7, "X", c1.contract_id, "RE0016")
    _eq(del1.ok and not bool(del1.trip_closed), "B-02a delivering ct1 does not close trip")
    _eq(absf(l2.get_carrier_cash("X") - 4.5) <= EPS and absf(l2.get_escrow_total() - 4.5) <= EPS, "B-02a ct2 escrow still held")
    _eq(l2.get_state_view().contracts[c2.contract_id].state == "in_transit", "B-02a ct2 remains in_transit")
    var del2: Dictionary = l2.deliver("m-del2", 6, 7, "X", c2.contract_id, "RE0016")
    _eq(del2.ok and bool(del2.trip_closed), "B-02a delivering ct2 closes trip")
    _eq(absf(l2.get_carrier_cash("X") - 9.0) <= EPS and absf(l2.get_escrow_total()) <= EPS, "B-02a final X=9 escrow=0")
    print("B-02a PASS")


func _test_b02b() -> void:
    # 4 units bulk depart day 5 -> reject day 6, wrong dest, wrong carrier; deliver day 7 -> A=1, X=9, dest=4, cost=168, freight=9
    var l = Ledger.new()
    _eq(l.configure(_base_config()).ok, "B-02b configure")
    var d: Dictionary = l.deposit("b2b-d", 0, 5, "A", "LOT-FE-1", 4, 5)
    var a: Dictionary = l.accept("b2b-a", 1, 5, "X", d.post_id, 4)
    _eq(a.ok and absf(float(a.total_reward) - 9.0) <= EPS, "B-02b accept 4 = 9.0")
    _eq(l.depart("b2b-dep", 2, 5, "X", a.trip_id).ok, "B-02b depart day 5")
    _eq(not l.deliver("b2b-d6", 3, 6, "X", a.contract_id, "RE0016").ok, "B-02b reject day 6 early")
    _eq(not l.deliver("b2b-wrong-dst", 3, 7, "X", a.contract_id, "RE0017").ok, "B-02b reject wrong dest")
    _eq(not l.deliver("b2b-wrong-car", 3, 7, "Y", a.contract_id, "RE0016").ok, "B-02b reject wrong carrier")
    var del: Dictionary = l.deliver("b2b-ok", 3, 7, "X", a.contract_id, "RE0016")
    _eq(del.ok and bool(del.trip_closed), "B-02b deliver day 7 ok")
    # Resend must be idempotent
    var del_r: Dictionary = l.deliver("b2b-ok", 3, 7, "X", a.contract_id, "RE0016")
    _eq(del_r.ok and bool(del_r.replayed), "B-02b deliver replay ok")
    _eq(absf(l.get_owner_cash("A") - 1.0) <= EPS and absf(l.get_carrier_cash("X") - 9.0) <= EPS, "B-02b A=1 X=9")
    var loc: Dictionary = l.get_location_summary("PR036")
    _eq(int(loc.total_qty) == 4 and absf(float(loc.total_cost) - 168.0) <= EPS and absf(float(loc.total_paid_freight) - 9.0) <= EPS, "B-02b cost=168 freight=9")

    # Reverse route 16->17 tin 1 unit = 4.5G
    var cfg_rev := {
        "day": 5,
        "locations": ["RE0016", "RE0017"],
        "routes": [{"from": "RE0016", "to": "RE0017", "days": 2}],
        "products": {"PR020": {"size": 3}},
        "owners": {"A": 10.0},
        "carriers": {"X": {"cash": 0.0, "capacity": 12}},
        "lots": [{
            "lot_id": "LOT-TIN-R", "owner": "A", "pid": "PR020", "qty": 1,
            "cost_total": 48.0, "paid_freight": 0.0, "location": "RE0016",
            "origin": "RE0016", "port": "RE0016", "destination": "RE0017", "available_day": 5,
        }],
    }
    var lr = Ledger.new()
    _eq(lr.configure(cfg_rev).ok, "B-02b reverse configure")
    var dr: Dictionary = lr.deposit("rev-d", 0, 5, "A", "LOT-TIN-R", 1, 5)
    var ar: Dictionary = lr.accept("rev-a", 1, 5, "X", dr.post_id, 1)
    _eq(ar.ok and absf(float(ar.total_reward) - 4.5) <= EPS, "B-02b reverse tin 1 = 4.5")
    _eq(lr.depart("rev-dep", 2, 5, "X", ar.trip_id).ok, "B-02b reverse depart")
    _eq(lr.deliver("rev-del", 3, 7, "X", ar.contract_id, "RE0017").ok, "B-02b reverse deliver")
    _eq(absf(lr.get_carrier_cash("X") - 4.5) <= EPS and lr.get_sellable_qty("A", "RE0017", "PR020") == 1, "B-02b reverse end")
    print("B-02b PASS")


func _test_b01() -> void:
    # Real mr4_sandbox.tscn fixture verifying existing mr5b_dispatch.escrow() coexistence & 0-goods rejection.
    # NOTE: Does NOT invoke daily advance(); clearly distinguishes escrow check from daily integration.
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    var m = scene.market
    var w = scene.world
    _eq(m.ready(), "B-01 sandbox ready")
    var baseline_stock: Dictionary = w.stock.duplicate(true)
    var baseline_funds: Dictionary = w._market_trial_funds().duplicate(true)
    var baseline_book: Dictionary = m.core._purpose_book.duplicate(true)
    var baseline_escrow: float = m.dispatch.escrow(m)
    _eq(is_finite(baseline_escrow), "B-01 baseline dispatch.escrow finite")

    # Find an idle carrier trader managed by m.areas (and not in relay)
    var actor := {}
    for a in w.traders:
        if not m.areas.has(a.id):
            continue
        if m.relay != null and not m.relay.assignment(a.id).is_empty():
            continue
        if not a.enroute and a.cargo.is_empty():
            actor = a
            break
    _eq(not actor.is_empty(), "B-01 found idle carrier actor")
    if not actor.is_empty():
        var src_city: String = actor.city
        var dst_city: String = ""
        for c in w.cities.keys():
            if String(c) != src_city:
                dst_city = String(c)
                break
        var pid := "PR036"
        var sz: int = int(w.products[pid].size)
        var jid: int = int(m.core._purpose_book.next_reservation)
        var j_ok := {
            "job_id": jid,
            "actor": actor.id,
            "src": src_city,
            "dest": dst_city,
            "departure_day": w.day,
            "eta": w.day + 2,
            "buy": dst_city + "/smith/" + pid + "/buy",
            "buy_id": 1001,
            "purpose": "smith",
            "pid": pid,
            "size": sz,
            "quantity": 1,
            "ask": 42.0,
            "goods": 42.0,
            "reserved_goods": 42.0,
            "reward": 4.5,
            "reserved_reward": 4.5,
        }
        var trip_ok := {
            "actor": actor.id,
            "src": src_city,
            "dest": dst_city,
            "departure_day": w.day,
            "eta": w.day + 2,
            "load_used": sz,
            "jobs": [j_ok],
        }
        var saved_enroute: bool = actor.enroute
        var saved_dest: String = actor.dest
        var saved_arr: int = actor.arrival_day
        actor.enroute = true
        actor.dest = dst_city
        actor.arrival_day = w.day + 2
        actor["carrier_job"] = trip_ok
        m.core._purpose_book.reservations[str(jid)] = {
            "id": jid, "city": dst_city, "key": j_ok.buy, "buy_id": 1001,
            "purpose": "smith", "pid": pid, "eta": w.day + 2, "remaining": 1, "state": "reserved",
        }
        var esc_pos: float = m.dispatch.escrow(m)
        _eq(is_finite(esc_pos) and absf(esc_pos - (baseline_escrow + 46.5)) <= EPS, "B-01 positive-goods COMMERCIAL escrow passes (+46.5G)")

        # Adding independent M2-1 deposit of 4 iron must produce ZERO delta on existing sandbox
        var stock_with_trip: Dictionary = w.stock.duplicate(true)
        var funds_with_trip: Dictionary = w._market_trial_funds().duplicate(true)
        var book_with_trip: Dictionary = m.core._purpose_book.duplicate(true)
        var l = Ledger.new()
        _eq(l.configure(_base_config()).ok, "B-01 ledger configure")
        _eq(l.deposit("b1-dep", 0, 5, "A", "LOT-FE-1", 4, 5).ok, "B-01 ledger deposit 4")
        _eq(l.get_sellable_qty("A", "RE0017", "PR036") == 0, "B-01 owner sellable=0 after deposit")
        _eq(w.stock == stock_with_trip and w._market_trial_funds() == funds_with_trip and m.core._purpose_book == book_with_trip, "B-01 zero delta on world stock/funds/book")
        _eq(absf(m.dispatch.escrow(m) - esc_pos) <= EPS, "B-01 zero delta on dispatch.escrow")

        # Zero-goods COMMERCIAL trip must be rejected (NAN) by existing mr5b_dispatch.escrow
        var j_zero: Dictionary = j_ok.duplicate(true)
        j_zero["ask"] = 0.0
        j_zero["goods"] = 0.0
        j_zero["reserved_goods"] = 0.0
        actor["carrier_job"]["jobs"] = [j_zero]
        var esc_zero: float = m.dispatch.escrow(m)
        _eq(is_nan(esc_zero), "B-01 zero-goods COMMERCIAL rejected (NAN) by dispatch.escrow")

        # Cleanly restore actor & book
        m.core._purpose_book.reservations.erase(str(jid))
        actor.erase("carrier_job")
        actor.enroute = saved_enroute
        actor.dest = saved_dest
        actor.arrival_day = saved_arr
        _eq(w.stock == baseline_stock and w._market_trial_funds() == baseline_funds and m.core._purpose_book == baseline_book, "B-01 sandbox restored cleanly")
    scene.free()
    print("B-01 PASS (mr5b_dispatch.escrow check only; daily advance transition NOT executed)")


func _test_b03() -> void:
    var faults := ["stock_short", "cash_short", "id_collision", "stale_version", "replan_fail"]
    # Fault injection on accept
    var l = Ledger.new()
    _eq(l.configure(_base_config()).ok, "B-03 configure")
    var d: Dictionary = l.deposit("b3-d", 0, 5, "A", "LOT-FE-1", 4, 5)
    var s_acc: Dictionary = l.get_state_view()
    for f in faults:
        _eq(not l.accept("b3-a", 1, 5, "X", d.post_id, 2, "", f).ok, "B-03 accept fault " + f)
        _eq(l.get_state_view() == s_acc, "B-03 accept fault keeps exact state: " + f)
    var a: Dictionary = l.accept("b3-a", 1, 5, "X", d.post_id, 2)
    _eq(a.ok, "B-03 accept retry succeeds once")
    _eq(bool(l.accept("b3-a", 1, 5, "X", d.post_id, 2).replayed), "B-03 accept resend replayed")

    # Fault injection on depart
    var s_dep: Dictionary = l.get_state_view()
    for f in faults:
        _eq(not l.depart("b3-dep", 2, 5, "X", a.trip_id, f).ok, "B-03 depart fault " + f)
        _eq(l.get_state_view() == s_dep, "B-03 depart fault keeps exact state: " + f)
    _eq(l.depart("b3-dep", 2, 5, "X", a.trip_id).ok, "B-03 depart retry succeeds once")

    # Fault injection on deliver
    var s_del: Dictionary = l.get_state_view()
    for f in faults:
        _eq(not l.deliver("b3-del", 3, 7, "X", a.contract_id, "RE0016", f).ok, "B-03 deliver fault " + f)
        _eq(l.get_state_view() == s_del, "B-03 deliver fault keeps exact state: " + f)
    _eq(l.deliver("b3-del", 3, 7, "X", a.contract_id, "RE0016").ok, "B-03 deliver retry succeeds once")
    _eq(absf(l.get_carrier_cash("X") - 6.0) <= EPS and absf(l.get_owner_cash("A") - 4.0) <= EPS, "B-03 final balances exact")
    print("B-03 PASS")


func _restore_via_mode(cfg: Dictionary, sp: Dictionary, use_bytes: bool, label: String):
    var target: Variant = sp
    if use_bytes:
        var raw: PackedByteArray = var_to_bytes(sp)
        _eq(raw.size() > 0, label + " var_to_bytes non-empty")
        var decoded: Variant = bytes_to_var(raw)
        _eq(typeof(decoded) == TYPE_DICTIONARY, label + " bytes_to_var returns Dictionary")
        if typeof(decoded) == TYPE_DICTIONARY:
            var dd: Dictionary = decoded
            _eq(typeof(dd.get("schema_version")) == TYPE_INT, label + " schema_version stays TYPE_INT")
            if typeof(dd.get("state")) == TYPE_DICTIONARY:
                var dst: Dictionary = dd["state"]
                _eq(typeof(dst.get("version")) == TYPE_INT, label + " state.version stays TYPE_INT")
                _eq(typeof(dst.get("day")) == TYPE_INT, label + " state.day stays TYPE_INT")
                if typeof(dst.get("counters")) == TYPE_DICTIONARY:
                    _eq(typeof(dst["counters"].get("next_event_id")) == TYPE_INT, label + " next_event_id stays TYPE_INT")
                if typeof(dst.get("items")) == TYPE_DICTIONARY:
                    for iid in dst["items"].keys():
                        var it: Dictionary = dst["items"][iid]
                        _eq(typeof(it.get("qty")) == TYPE_INT, label + " item.qty stays TYPE_INT")
                        _eq(typeof(it.get("available_day")) == TYPE_INT, label + " item.available_day stays TYPE_INT")
        target = decoded
    var restored = Ledger.new()
    _eq(restored.restore_snapshot(target, cfg).ok, label + " restore ok")
    return restored


func _run_checkpoint_scenario(target_step: int, restore_at: int, use_bytes: bool = false) -> Dictionary:
    # 5 steps: 1=deposit, 2=partial accept (X=1, Y=1), 3=depart X+Y, 4=deliver X, 5=deliver Y
    var mode := "dict"
    if use_bytes:
        mode = "bytes"
    var cfg := _base_config()
    var l = Ledger.new()
    l.configure(cfg)
    var results := []
    var r1: Dictionary = l.deposit("ck-d", 0, 5, "A", "LOT-FE-1", 4, 5)
    results.append(r1)
    if restore_at == 1:
        var sp: Dictionary = l.export_snapshot().snapshot
        l = _restore_via_mode(cfg, sp, use_bytes, "B-03a " + mode + "@1")
    if target_step >= 2:
        var rx: Dictionary = l.accept("ck-ax", 1, 5, "X", r1.post_id, 1)
        var ry: Dictionary = l.accept("ck-ay", 2, 5, "Y", r1.post_id, 1)
        results.append(rx)
        results.append(ry)
        if restore_at == 2:
            var sp2: Dictionary = l.export_snapshot().snapshot
            l = _restore_via_mode(cfg, sp2, use_bytes, "B-03a " + mode + "@2")
        if target_step >= 3:
            var dx: Dictionary = l.depart("ck-dx", 3, 5, "X", rx.trip_id)
            var dy: Dictionary = l.depart("ck-dy", 4, 5, "Y", ry.trip_id)
            results.append(dx)
            results.append(dy)
            if restore_at == 3:
                var sp3: Dictionary = l.export_snapshot().snapshot
                l = _restore_via_mode(cfg, sp3, use_bytes, "B-03a " + mode + "@3")
            if target_step >= 4:
                var lx: Dictionary = l.deliver("ck-lx", 5, 7, "X", rx.contract_id, "RE0016")
                results.append(lx)
                if restore_at == 4:
                    var sp4: Dictionary = l.export_snapshot().snapshot
                    l = _restore_via_mode(cfg, sp4, use_bytes, "B-03a " + mode + "@4")
                if target_step >= 5:
                    var ly: Dictionary = l.deliver("ck-ly", 6, 7, "Y", ry.contract_id, "RE0016")
                    results.append(ly)
                    if restore_at == 5:
                        var sp5: Dictionary = l.export_snapshot().snapshot
                        l = _restore_via_mode(cfg, sp5, use_bytes, "B-03a " + mode + "@5")
    return {"results": results, "state": l.get_state_view()}


func _test_b03a() -> void:
    var baseline := _run_checkpoint_scenario(5, 0, false)
    for cp in [1, 2, 3, 4, 5]:
        var res := _run_checkpoint_scenario(5, cp, false)
        _eq(res.results == baseline.results, "B-03a dict results match at checkpoint " + str(cp))
        _eq(res.state == baseline.state, "B-03a dict final state matches at checkpoint " + str(cp))
        var res_b := _run_checkpoint_scenario(5, cp, true)
        _eq(res_b.results == baseline.results, "B-03a bytes results match at checkpoint " + str(cp))
        _eq(res_b.state == baseline.state, "B-03a bytes final state matches at checkpoint " + str(cp))

    # Corruption rejection & existing live state preservation
    var cfg := _base_config()
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "B-03a guard configure")
    var d: Dictionary = l.deposit("g-d", 0, 5, "A", "LOT-FE-1", 4, 5)
    var ax: Dictionary = l.accept("g-ax", 1, 5, "X", d.post_id, 1)
    var snap_valid: Dictionary = l.export_snapshot().snapshot
    var live_before: Dictionary = l.get_state_view()

    # Build corrupted variants covering Spec §4
    var corruptions := []

    var s_ver := snap_valid.duplicate(true)
    s_ver["schema_version"] = 99
    corruptions.append(["unsupported_version", s_ver])

    var s_schema := snap_valid.duplicate(true)
    s_schema["schema"] = "bad_schema"
    corruptions.append(["unsupported_schema", s_schema])

    var s_hash := snap_valid.duplicate(true)
    s_hash["initial_hash"] = "0000"
    corruptions.append(["initial_hash_mismatch", s_hash])

    var s_dup_br := snap_valid.duplicate(true)
    var iks: Array = s_dup_br["state"]["items"].keys()
    s_dup_br["state"]["items"][iks[1]]["branch_id"] = s_dup_br["state"]["items"][iks[0]]["branch_id"]
    corruptions.append(["duplicate_branch_id", s_dup_br])

    var s_orphan := snap_valid.duplicate(true)
    var first_item: String = s_orphan["state"]["items"].keys()[0]
    s_orphan["state"]["items"][first_item]["lot_id"] = "LOT-GHOST"
    corruptions.append(["orphan_item_lot", s_orphan])

    var s_owner := snap_valid.duplicate(true)
    s_owner["state"]["lots"]["LOT-FE-1"]["owner"] = "Z"
    corruptions.append(["owner_change", s_owner])

    var s_dup_res := snap_valid.duplicate(true)
    var res_iid: String = s_dup_res["state"]["contracts"][ax.contract_id]["item_ids"][0]
    s_dup_res["state"]["contracts"][ax.contract_id]["item_ids"].append(res_iid)
    corruptions.append(["double_reservation", s_dup_res])

    var s_loc := snap_valid.duplicate(true)
    s_loc["state"]["items"][res_iid]["location"] = "RE0016"
    corruptions.append(["location_mismatch", s_loc])

    var s_ovf := snap_valid.duplicate(true)
    s_ovf["state"]["carriers"]["X"]["capacity"] = 1
    corruptions.append(["overload_capacity_tampered", s_ovf])

    var s_date := snap_valid.duplicate(true)
    s_date["state"]["day"] = 1
    corruptions.append(["date_reversal", s_date])

    var s_cash := snap_valid.duplicate(true)
    s_cash["state"]["owners"]["A"] = float(s_cash["state"]["owners"]["A"]) + 1.0
    corruptions.append(["cash_tampered", s_cash])

    var s_cost := snap_valid.duplicate(true)
    s_cost["state"]["items"][res_iid]["cost_total"] = float(s_cost["state"]["items"][res_iid]["cost_total"]) + 1.0
    corruptions.append(["cost_tampered", s_cost])

    var s_fr := snap_valid.duplicate(true)
    s_fr["state"]["items"][res_iid]["paid_freight"] = 1.0
    corruptions.append(["freight_tampered", s_fr])

    var s_ctr := snap_valid.duplicate(true)
    s_ctr["state"]["counters"]["next_contract_id"] = 1
    corruptions.append(["counter_too_low", s_ctr])

    var s_fqty := snap_valid.duplicate(true)
    s_fqty["state"]["items"][res_iid]["qty"] = 1.0
    corruptions.append(["float_qty", s_fqty])

    for pair in corruptions:
        var rr: Dictionary = l.restore_snapshot(pair[1], cfg)
        _eq(not rr.ok, "B-03a reject corruption: " + String(pair[0]))
        _eq(l.get_state_view() == live_before, "B-03a live state preserved after: " + String(pair[0]))

    # Valid restore into fresh ledger works with external config
    var fresh = Ledger.new()
    _eq(fresh.restore_snapshot(snap_valid, cfg).ok and fresh.get_state_view() == live_before, "B-03a valid restore into fresh ledger")
    print("B-03a PASS (5 checkpoints dict+bytes + ", corruptions.size(), " corruptions rejected)")


func _test_r2_1_available_day() -> void:
    # Deposit with postponed ready_day=8 (lot available_day=5); preserve postponement across dict & bytes restore.
    var cfg := _base_config()
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "R2-1 configure")
    var d: Dictionary = l.deposit("r21-d", 0, 5, "A", "LOT-FE-1", 2, 8)
    _eq(d.ok and int(d.available_day) == 8, "R2-1 deposit ready_day=8 ok")
    var sp: Dictionary = l.export_snapshot().snapshot

    # Restore via dict and bytes; verify premature accept on day 7 rejected, day 8 succeeds.
    var l_d = _restore_via_mode(cfg, sp, false, "R2-1 dict")
    var pre_d: Dictionary = l_d.get_state_view()
    _eq(not l_d.accept("r21-early-d", 1, 7, "X", d.post_id, 1).ok, "R2-1 dict reject accept on day 7")
    _eq(l_d.get_state_view() == pre_d, "R2-1 dict state unchanged after day 7 reject")
    var acc_d: Dictionary = l_d.accept("r21-ok-d", 1, 8, "X", d.post_id, 1)
    _eq(acc_d.ok, "R2-1 dict accept on day 8 succeeds")

    var l_b = _restore_via_mode(cfg, sp, true, "R2-1 bytes")
    var pre_b: Dictionary = l_b.get_state_view()
    _eq(not l_b.accept("r21-early-b", 1, 7, "X", d.post_id, 1).ok, "R2-1 bytes reject accept on day 7")
    _eq(l_b.get_state_view() == pre_b, "R2-1 bytes state unchanged after day 7 reject")
    var acc_b: Dictionary = l_b.accept("r21-ok-b", 1, 8, "X", d.post_id, 1)
    _eq(acc_b.ok and l_b.depart("r21-dep-b", 2, 8, "X", acc_b.trip_id).ok and l_b.deliver("r21-del-b", 3, 10, "X", acc_b.contract_id, "RE0016").ok, "R2-1 bytes accept/depart/deliver on day 8->10 succeeds")

    # Find port_open item (ready_day=8) and owner_origin item (available_day=5).
    var port_iid := ""
    var orig_iid := ""
    for iid in sp["state"]["items"].keys():
        var it: Dictionary = sp["state"]["items"][iid]
        if String(it["state"]) == "port_open":
            port_iid = String(iid)
        elif String(it["state"]) == "owner_origin":
            orig_iid = String(iid)
    _eq(not port_iid.is_empty() and not orig_iid.is_empty(), "R2-1 found port_open and owner_origin items")

    # Snapshot after day 8 accept for premature-accept history test
    var sp_acc: Dictionary = l_d.export_snapshot().snapshot

    var bad_cases := []
    var s_tamper := sp.duplicate(true)
    s_tamper["state"]["items"][port_iid]["available_day"] = 5
    bad_cases.append(["tamper_available_day_8_to_5", s_tamper])

    var s_miss := sp.duplicate(true)
    s_miss["state"]["items"][port_iid].erase("available_day")
    bad_cases.append(["missing_available_day", s_miss])

    var s_float := sp.duplicate(true)
    s_float["state"]["items"][port_iid]["available_day"] = 8.0
    bad_cases.append(["float_available_day", s_float])

    var s_bool := sp.duplicate(true)
    s_bool["state"]["items"][port_iid]["available_day"] = true
    bad_cases.append(["bool_available_day", s_bool])

    var s_neg := sp.duplicate(true)
    s_neg["state"]["items"][port_iid]["available_day"] = -1
    bad_cases.append(["negative_available_day", s_neg])

    var s_big := sp.duplicate(true)
    s_big["state"]["items"][port_iid]["available_day"] = 100000000
    bad_cases.append(["overflow_available_day", s_big])

    var s_orig_low := sp.duplicate(true)
    s_orig_low["state"]["items"][orig_iid]["available_day"] = 4
    bad_cases.append(["origin_available_day_before_lot", s_orig_low])

    var s_orig_hi := sp.duplicate(true)
    s_orig_hi["state"]["items"][orig_iid]["available_day"] = 6
    bad_cases.append(["origin_available_day_mismatch_lot", s_orig_hi])

    var s_dep_hist := sp.duplicate(true)
    s_dep_hist["state"]["history"][0]["data"]["available_day"] = 5
    bad_cases.append(["deposit_history_available_day_mismatch", s_dep_hist])

    var s_early_acc := sp_acc.duplicate(true)
    s_early_acc["state"]["history"][1]["day"] = 7
    bad_cases.append(["accept_event_before_available_day", s_early_acc])

    var live_before: Dictionary = l.get_state_view()
    for pair in bad_cases:
        var rr: Dictionary = l.restore_snapshot(pair[1], cfg)
        _eq(not rr.ok, "R2-1 reject " + String(pair[0]))
        _eq(l.get_state_view() == live_before, "R2-1 live state preserved after " + String(pair[0]))
    print("R2-1 PASS (", bad_cases.size(), " corruptions rejected + day 7/8 postponement preserved)")


func _test_r2_2_history_consistency() -> void:
    var cfg := _base_config()
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "R2-2 configure")
    var d: Dictionary = l.deposit("r22-d", 0, 5, "A", "LOT-FE-1", 4, 5)
    var a: Dictionary = l.accept("r22-a", 1, 5, "X", d.post_id, 1)
    _eq(d.ok and a.ok, "R2-2 deposit & accept ok")
    var sp: Dictionary = l.export_snapshot().snapshot
    var live_before: Dictionary = l.get_state_view()

    var bad_cases := []
    var s_empty := sp.duplicate(true)
    s_empty["state"]["history"] = []
    bad_cases.append(["empty_history", s_empty])

    var s_miss1 := sp.duplicate(true)
    s_miss1["state"]["history"].remove_at(1)
    bad_cases.append(["missing_history_entry", s_miss1])

    var s_dup_op := sp.duplicate(true)
    s_dup_op["state"]["history"][1]["op_id"] = "r22-d"
    bad_cases.append(["duplicate_history_op_id", s_dup_op])

    var s_dup_ev := sp.duplicate(true)
    s_dup_ev["state"]["history"][1]["event_id"] = "EV-000001"
    bad_cases.append(["duplicate_event_id", s_dup_ev])

    var s_swap_ev := sp.duplicate(true)
    var e0: Dictionary = s_swap_ev["state"]["history"][0]
    var e1: Dictionary = s_swap_ev["state"]["history"][1]
    s_swap_ev["state"]["history"] = [e1, e0]
    bad_cases.append(["out_of_order_event_id", s_swap_ev])

    var s_orphan_op := sp.duplicate(true)
    s_orphan_op["state"]["op_log"]["op-orphan"] = {"payload_hash": "deadbeef", "result": {"ok": true, "replayed": false, "event_id": "EV-000099", "version": 99}}
    bad_cases.append(["orphan_op_log_entry", s_orphan_op])

    var s_op_miss := sp.duplicate(true)
    s_op_miss["state"]["history"][1]["op_id"] = "r22-missing"
    bad_cases.append(["history_op_id_not_in_op_log", s_op_miss])

    var s_hver := sp.duplicate(true)
    s_hver["state"]["history"][1]["version"] = 1
    bad_cases.append(["history_version_mismatch", s_hver])

    var s_ev_ctr := sp.duplicate(true)
    s_ev_ctr["state"]["counters"]["next_event_id"] = 4
    bad_cases.append(["next_event_id_version_mismatch", s_ev_ctr])

    var s_res_ev := sp.duplicate(true)
    s_res_ev["state"]["op_log"]["r22-a"]["result"]["event_id"] = "EV-999999"
    bad_cases.append(["op_log_result_event_id_mismatch", s_res_ev])

    var s_res_ver := sp.duplicate(true)
    s_res_ver["state"]["op_log"]["r22-a"]["result"]["version"] = 99
    bad_cases.append(["op_log_result_version_mismatch", s_res_ver])

    var s_res_ok := sp.duplicate(true)
    s_res_ok["state"]["op_log"]["r22-a"]["result"]["ok"] = false
    bad_cases.append(["op_log_result_not_ok", s_res_ok])

    var s_res_rep := sp.duplicate(true)
    s_res_rep["state"]["op_log"]["r22-a"]["result"]["replayed"] = true
    bad_cases.append(["op_log_result_replayed_true", s_res_rep])

    var s_dep_post := sp.duplicate(true)
    s_dep_post["state"]["op_log"]["r22-d"]["result"]["post_id"] = "POST-999999"
    bad_cases.append(["deposit_result_post_id_mismatch", s_dep_post])

    var s_acc_ct := sp.duplicate(true)
    s_acc_ct["state"]["op_log"]["r22-a"]["result"]["contract_id"] = "CT-999999"
    bad_cases.append(["accept_result_contract_id_mismatch", s_acc_ct])

    var s_acc_qty := sp.duplicate(true)
    s_acc_qty["state"]["op_log"]["r22-a"]["result"]["qty"] = 2
    bad_cases.append(["accept_result_qty_mismatch", s_acc_qty])

    for pair in bad_cases:
        var rr: Dictionary = l.restore_snapshot(pair[1], cfg)
        _eq(not rr.ok, "R2-2 reject " + String(pair[0]))
        _eq(l.get_state_view() == live_before, "R2-2 live state preserved after " + String(pair[0]))

    # Idempotent replay preserved after bytes restore
    var l_r = _restore_via_mode(cfg, sp, true, "R2-2 replay bytes")
    var before_rep: Dictionary = l_r.get_state_view()
    var d_rep: Dictionary = l_r.deposit("r22-d", 0, 5, "A", "LOT-FE-1", 4, 5)
    var a_rep: Dictionary = l_r.accept("r22-a", 1, 5, "X", d.post_id, 1)
    _eq(d_rep.ok and bool(d_rep.replayed) and String(d_rep.event_id) == String(d.event_id), "R2-2 deposit replay ok")
    _eq(a_rep.ok and bool(a_rep.replayed) and String(a_rep.event_id) == String(a.event_id), "R2-2 accept replay ok")
    _eq(l_r.get_state_view() == before_rep, "R2-2 replay keeps state exact")
    print("R2-2 PASS (", bad_cases.size(), " history/op_log corruptions rejected + replay preserved)")


func _test_r2_3_corrupt_types() -> void:
    var cfg := _base_config()
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "R2-3 configure")
    var d: Dictionary = l.deposit("r23-d", 0, 5, "A", "LOT-FE-1", 4, 5)
    var a: Dictionary = l.accept("r23-a", 1, 5, "X", d.post_id, 1)
    var sp: Dictionary = l.export_snapshot().snapshot
    var live_before: Dictionary = l.get_state_view()
    var post_id: String = String(d.post_id)
    var trip_id: String = String(a.trip_id)
    var ct_id: String = String(a.contract_id)
    var item_id: String = String(sp["state"]["contracts"][ct_id]["item_ids"][0])

    var bad_cases := []
    var s0 := sp.duplicate(true)
    s0["schema"] = 123
    bad_cases.append(["snap_schema_int", s0])

    var s1 := sp.duplicate(true)
    s1["initial_hash"] = 123
    bad_cases.append(["snap_initial_hash_int", s1])

    var s2 := sp.duplicate(true)
    s2["state"] = "not_a_dict"
    bad_cases.append(["snap_state_str", s2])

    var s3 := sp.duplicate(true)
    s3["state"]["counters"] = "not_a_dict"
    bad_cases.append(["counters_str", s3])

    var s4 := sp.duplicate(true)
    s4["state"]["counters"].erase("next_branch")
    bad_cases.append(["counters_missing_next_branch", s4])

    var s5 := sp.duplicate(true)
    s5["state"]["counters"]["next_branch"] = []
    bad_cases.append(["counters_next_branch_array", s5])

    var s6 := sp.duplicate(true)
    s6["state"]["owners"] = []
    bad_cases.append(["owners_array", s6])

    var s7 := sp.duplicate(true)
    s7["state"]["carriers"]["X"] = "not_a_dict"
    bad_cases.append(["carrier_entry_str", s7])

    var s8 := sp.duplicate(true)
    s8["state"]["carriers"]["X"].erase("cash")
    bad_cases.append(["carrier_missing_cash", s8])

    var s9 := sp.duplicate(true)
    s9["state"]["lots"]["LOT-FE-1"] = "not_a_dict"
    bad_cases.append(["lot_entry_str", s9])

    var s10 := sp.duplicate(true)
    s10["state"]["lots"]["LOT-FE-1"]["owner"] = 123
    bad_cases.append(["lot_owner_int", s10])

    var s11 := sp.duplicate(true)
    s11["state"]["posts"][post_id] = "not_a_dict"
    bad_cases.append(["post_entry_str", s11])

    var s12 := sp.duplicate(true)
    s12["state"]["trips"][trip_id] = "not_a_dict"
    bad_cases.append(["trip_entry_str", s12])

    var s13 := sp.duplicate(true)
    s13["state"]["trips"][trip_id]["depart_day"] = null
    bad_cases.append(["trip_depart_day_null", s13])

    var s14 := sp.duplicate(true)
    s14["state"]["trips"][trip_id]["contract_ids"] = [123]
    bad_cases.append(["trip_contract_ids_int_elem", s14])

    var s15 := sp.duplicate(true)
    s15["state"]["contracts"][ct_id] = "not_a_dict"
    bad_cases.append(["contract_entry_str", s15])

    var s16 := sp.duplicate(true)
    s16["state"]["contracts"][ct_id].erase("days")
    bad_cases.append(["contract_missing_days", s16])

    var s17 := sp.duplicate(true)
    s17["state"]["contracts"][ct_id]["item_ids"] = [123]
    bad_cases.append(["contract_item_ids_int_elem", s17])

    var s18 := sp.duplicate(true)
    s18["state"]["items"][item_id] = "not_a_dict"
    bad_cases.append(["item_entry_str", s18])

    var s19 := sp.duplicate(true)
    s19["state"]["items"][item_id].erase("location")
    bad_cases.append(["item_missing_location", s19])

    var s20 := sp.duplicate(true)
    s20["state"]["items"][item_id]["state"] = 123
    bad_cases.append(["item_state_int", s20])

    var s21 := sp.duplicate(true)
    s21["state"]["op_log"] = []
    bad_cases.append(["op_log_array", s21])

    var s22 := sp.duplicate(true)
    s22["state"]["op_log"]["r23-d"] = "not_a_dict"
    bad_cases.append(["op_log_entry_str", s22])

    var s23 := sp.duplicate(true)
    s23["state"]["history"] = {}
    bad_cases.append(["history_dict", s23])

    var s24 := sp.duplicate(true)
    s24["state"]["history"] = ["not_a_dict"]
    bad_cases.append(["history_entry_str", s24])

    for pair in bad_cases:
        var rr: Dictionary = l.restore_snapshot(pair[1], cfg)
        _eq(not rr.ok, "R2-3 reject " + String(pair[0]))
        _eq(l.get_state_view() == live_before, "R2-3 live state preserved after " + String(pair[0]))
    print("R2-3 PASS (", bad_cases.size(), " corrupted type/field cases rejected without error)")


func _test_r3_1_port_open_post_consistency() -> void:
    var cfg := {
        "day": 5,
        "locations": ["RE0017", "RE0016", "RE0018"],
        "routes": [
            {"from": "RE0017", "to": "RE0016", "days": 2},
            {"from": "RE0016", "to": "RE0017", "days": 2},
            {"from": "RE0017", "to": "RE0018", "days": 3},
        ],
        "products": {"PR036": {"size": 3}, "PR020": {"size": 3}},
        "owners": {"A": 50.0, "B": 50.0},
        "carriers": {
            "X": {"cash": 0.0, "capacity": 12, "external_load": 0},
            "Y": {"cash": 0.0, "capacity": 12, "external_load": 0},
        },
        "lots": [
            {"lot_id": "L-A-FE", "owner": "A", "pid": "PR036", "qty": 2, "cost_total": 84.0, "paid_freight": 0.0, "location": "RE0017", "origin": "RE0017", "port": "RE0017", "destination": "RE0016", "available_day": 5},
            {"lot_id": "L-B-FE", "owner": "B", "pid": "PR036", "qty": 1, "cost_total": 42.0, "paid_freight": 0.0, "location": "RE0017", "origin": "RE0017", "port": "RE0017", "destination": "RE0016", "available_day": 5},
            {"lot_id": "L-A-TIN", "owner": "A", "pid": "PR020", "qty": 1, "cost_total": 48.0, "paid_freight": 0.0, "location": "RE0017", "origin": "RE0017", "port": "RE0017", "destination": "RE0016", "available_day": 5},
            {"lot_id": "L-A-REV", "owner": "A", "pid": "PR036", "qty": 1, "cost_total": 42.0, "paid_freight": 0.0, "location": "RE0016", "origin": "RE0016", "port": "RE0016", "destination": "RE0017", "available_day": 5},
            {"lot_id": "L-A-DST", "owner": "A", "pid": "PR036", "qty": 1, "cost_total": 42.0, "paid_freight": 0.0, "location": "RE0017", "origin": "RE0017", "port": "RE0017", "destination": "RE0018", "available_day": 5},
        ],
    }
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "R3-1 configure")
    var da: Dictionary = l.deposit("r31-a", 0, 5, "A", "L-A-FE", 2, 5)
    var db: Dictionary = l.deposit("r31-b", 1, 5, "B", "L-B-FE", 1, 5)
    var dt: Dictionary = l.deposit("r31-t", 2, 5, "A", "L-A-TIN", 1, 5)
    var dr: Dictionary = l.deposit("r31-r", 3, 5, "A", "L-A-REV", 1, 5)
    var dd: Dictionary = l.deposit("r31-d", 4, 5, "A", "L-A-DST", 1, 5)
    _eq(da.ok and db.ok and dt.ok and dr.ok and dd.ok, "R3-1 deposits ok")
    var sp: Dictionary = l.export_snapshot().snapshot
    var live_before: Dictionary = l.get_state_view()
    var a_iid := ""
    for iid in sp["state"]["items"].keys():
        if String(sp["state"]["items"][iid]["lot_id"]) == "L-A-FE":
            a_iid = String(iid)
            break
    _eq(not a_iid.is_empty(), "R3-1 found L-A-FE port_open item")

    var swap_targets := [
        ["owner", String(db.post_id)],
        ["pid", String(dt.post_id)],
        ["route_rev", String(dr.post_id)],
        ["dest_days", String(dd.post_id)],
    ]
    var checked := 0
    for pair in swap_targets:
        var tag: String = String(pair[0])
        var bad_post: String = String(pair[1])

        # 1) Swap item.post_id only (caught by deposit history post_id check)
        var s_item_only := sp.duplicate(true)
        s_item_only["state"]["items"][a_iid]["post_id"] = bad_post
        var r1: Dictionary = l.restore_snapshot(s_item_only, cfg)
        _eq(not r1.ok and String(r1.get("reason", "")) == "item_post_deposit_mismatch", "R3-1 reject item-only swap " + tag)
        _eq(l.get_state_view() == live_before, "R3-1 live preserved item-only swap " + tag)
        checked += 1

        # 2) Swap item.post_id AND deposit history/op_log post_id together (caught by lot vs post metadata check)
        var s_both := sp.duplicate(true)
        s_both["state"]["items"][a_iid]["post_id"] = bad_post
        s_both["state"]["history"][0]["data"]["post_id"] = bad_post
        s_both["state"]["op_log"]["r31-a"]["result"]["post_id"] = bad_post
        var r2: Dictionary = l.restore_snapshot(s_both, cfg)
        _eq(not r2.ok and String(r2.get("reason", "")) == "port_open_post_lot_mismatch", "R3-1 reject synced swap " + tag)
        _eq(l.get_state_view() == live_before, "R3-1 live preserved synced swap " + tag)
        checked += 1

    # 3) Tamper deposit history/op_log post_id while leaving item.post_id valid
    var s_hist := sp.duplicate(true)
    s_hist["state"]["history"][0]["data"]["post_id"] = String(db.post_id)
    s_hist["state"]["op_log"]["r31-a"]["result"]["post_id"] = String(db.post_id)
    var rh: Dictionary = l.restore_snapshot(s_hist, cfg)
    _eq(not rh.ok and String(rh.get("reason", "")) == "item_post_deposit_mismatch", "R3-1 reject history post_id mismatch")
    _eq(l.get_state_view() == live_before, "R3-1 live preserved history post_id mismatch")
    checked += 1

    # 4) Tamper post days (2 -> 3)
    var s_days := sp.duplicate(true)
    s_days["state"]["posts"][String(da.post_id)]["days"] = 3
    var rd: Dictionary = l.restore_snapshot(s_days, cfg)
    _eq(not rd.ok and String(rd.get("reason", "")) == "bad_post_route", "R3-1 reject post days tamper")
    _eq(l.get_state_view() == live_before, "R3-1 live preserved post days tamper")
    checked += 1

    # Normal split accept -> bytes restore -> idempotent resend -> remaining accept & deliver
    var acc1: Dictionary = l.accept("r31-acc1", 5, 5, "X", da.post_id, 1)
    _eq(acc1.ok and int(acc1.qty) == 1, "R3-1 split accept 1 ok")
    var sp_split: Dictionary = l.export_snapshot().snapshot
    var l_rest = _restore_via_mode(cfg, sp_split, true, "R3-1 split bytes")
    var pre_rep: Dictionary = l_rest.get_state_view()
    var rep_d: Dictionary = l_rest.deposit("r31-a", 0, 5, "A", "L-A-FE", 2, 5)
    var rep_a: Dictionary = l_rest.accept("r31-acc1", 5, 5, "X", da.post_id, 1)
    _eq(rep_d.ok and bool(rep_d.replayed) and String(rep_d.post_id) == String(da.post_id), "R3-1 deposit replay preserved")
    _eq(rep_a.ok and bool(rep_a.replayed) and String(rep_a.contract_id) == String(acc1.contract_id), "R3-1 accept replay preserved")
    _eq(l_rest.get_state_view() == pre_rep, "R3-1 replay keeps state exact")
    var acc2: Dictionary = l_rest.accept("r31-acc2", 6, 5, "Y", da.post_id, 1)
    _eq(acc2.ok and l_rest.depart("r31-dx", 7, 5, "X", acc1.trip_id).ok and l_rest.depart("r31-dy", 8, 5, "Y", acc2.trip_id).ok, "R3-1 remaining accept & depart ok")
    _eq(l_rest.deliver("r31-lx", 9, 7, "X", acc1.contract_id, "RE0016").ok and l_rest.deliver("r31-ly", 10, 7, "Y", acc2.contract_id, "RE0016").ok, "R3-1 split deliveries ok")
    _eq(l_rest.get_sellable_qty("A", "RE0016", "PR036") == 2, "R3-1 dest qty=2")
    print("R3-1 PASS (", checked, " corruptions rejected + split/restore/replay preserved)")


func _test_b04_export(trace_path: String) -> void:
    # Multi-lot, indivisible cost (100.0 / 3), partial multi-lot delivery, owner-balanced accounts
    var cfg := {
        "day": 10,
        "locations": ["RE0017", "RE0016"],
        "routes": [
            {"from": "RE0017", "to": "RE0016", "days": 2},
            {"from": "RE0016", "to": "RE0017", "days": 2},
        ],
        "products": {"PR036": {"size": 3}, "PR020": {"size": 3}},
        "owners": {"A": 25.0, "B": 15.0},
        "carriers": {
            "X": {"cash": 0.0, "capacity": 12, "external_load": 0},
            "Y": {"cash": 0.0, "capacity": 12, "external_load": 0},
        },
        "lots": [
            {
                "lot_id": "LOT-INDIV-1", "owner": "A", "pid": "PR036", "qty": 3,
                "cost_total": 100.0, "paid_freight": 0.0, "location": "RE0017",
                "origin": "RE0017", "port": "RE0017", "destination": "RE0016", "available_day": 10,
            },
            {
                "lot_id": "LOT-INDIV-2", "owner": "A", "pid": "PR036", "qty": 2,
                "cost_total": 85.0, "paid_freight": 0.0, "location": "RE0017",
                "origin": "RE0017", "port": "RE0017", "destination": "RE0016", "available_day": 10,
            },
            {
                "lot_id": "LOT-B-TIN", "owner": "B", "pid": "PR020", "qty": 3,
                "cost_total": 145.0, "paid_freight": 0.0, "location": "RE0016",
                "origin": "RE0016", "port": "RE0016", "destination": "RE0017", "available_day": 10,
            },
        ],
    }
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "B-04 configure")
    var steps := []
    var d1: Dictionary = l.deposit("b4-d1", 0, 10, "A", "LOT-INDIV-1", 3, 10)
    steps.append({"op": "deposit", "res": d1, "state": l.get_state_view()})
    var d2: Dictionary = l.deposit("b4-d2", 1, 10, "A", "LOT-INDIV-2", 2, 10)
    steps.append({"op": "deposit", "res": d2, "state": l.get_state_view()})
    var d3: Dictionary = l.deposit("b4-d3", 2, 10, "B", "LOT-B-TIN", 3, 10)
    steps.append({"op": "deposit", "res": d3, "state": l.get_state_view()})
    # Accept 1 from A (splits LOT-INDIV-1: 1/3 cost), then accept 3 more on X (spans remaining 2 of LOT-INDIV-1 + 1 of LOT-INDIV-2 -> indivisible freight!)
    var a1: Dictionary = l.accept("b4-a1", 3, 10, "Y", d1.post_id, 1)
    steps.append({"op": "accept", "res": a1, "state": l.get_state_view()})
    var a2: Dictionary = l.accept("b4-a2", 4, 10, "X", d1.post_id, 3)
    steps.append({"op": "accept", "res": a2, "state": l.get_state_view()})
    var dep_y: Dictionary = l.depart("b4-dy", 5, 10, "Y", a1.trip_id)
    steps.append({"op": "depart", "res": dep_y, "state": l.get_state_view()})
    var dep_x: Dictionary = l.depart("b4-dx", 6, 10, "X", a2.trip_id)
    steps.append({"op": "depart", "res": dep_x, "state": l.get_state_view()})
    var del_y: Dictionary = l.deliver("b4-ly", 7, 12, "Y", a1.contract_id, "RE0016")
    steps.append({"op": "deliver", "res": del_y, "state": l.get_state_view()})
    var del_x: Dictionary = l.deliver("b4-lx", 8, 12, "X", a2.contract_id, "RE0016")
    steps.append({"op": "deliver", "res": del_x, "state": l.get_state_view()})
    # Reuse Y (now closed) for B's reverse tin 2 units
    var ab: Dictionary = l.accept("b4-ab", 9, 12, "Y", d3.post_id, 2)
    steps.append({"op": "accept", "res": ab, "state": l.get_state_view()})
    var dep_b: Dictionary = l.depart("b4-db", 10, 12, "Y", ab.trip_id)
    steps.append({"op": "depart", "res": dep_b, "state": l.get_state_view()})
    var del_b: Dictionary = l.deliver("b4-lb", 11, 14, "Y", ab.contract_id, "RE0017")
    steps.append({"op": "deliver", "res": del_b, "state": l.get_state_view()})

    var payload := {"initial_config": cfg, "steps": steps, "final_state": l.get_state_view()}
    var f := FileAccess.open(trace_path, FileAccess.WRITE)
    _eq(f != null, "B-04 trace file open: " + trace_path)
    if f != null:
        f.store_string(JSON.stringify(payload, "", true, true))
        f.close()
    print("B-04 TRACE EXPORTED -> ", trace_path)


var _started := false


func _process(_delta: float) -> bool:
    if _started:
        return false
    _started = true
    var args := OS.get_cmdline_user_args()
    var trace_path := "user://b04_trace.json"
    if args.size() >= 1 and not String(args[0]).is_empty():
        trace_path = String(args[0])
    _test_a01_and_u1()
    _test_b01()
    _test_b01a()
    _test_b02()
    _test_b02a()
    _test_b02b()
    _test_b03()
    _test_b03a()
    _test_r2_1_available_day()
    _test_r2_2_history_consistency()
    _test_r2_3_corrupt_types()
    _test_r3_1_port_open_post_consistency()
    _test_b04_export(trace_path)
    if _failures.is_empty():
        print("M2-1 U3+R2+R3 RUNNER PASS")
        quit(0)
    else:
        printerr("M2-1 U3+R2+R3 RUNNER FAIL count=", _failures.size())
        quit(1)
    return true
