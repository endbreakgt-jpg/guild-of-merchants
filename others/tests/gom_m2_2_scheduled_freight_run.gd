extends SceneTree

# M2-2 T1 headless test runner (S01-S08) + trace export for independent Python audit.
# Zero economy daily updates, zero scene/UI coupling.

const Ledger = preload("res://scripts/m2_owned_freight.gd")
const EPS := 1e-7
const D := 10

var _failures := []
var _traces := {}


func _eq(cond: bool, msg: String) -> void:
    if not cond:
        _failures.append(msg)
        printerr("FAIL: " + msg)


func _sea_cfg_base(first_day: int = D) -> Dictionary:
    return {
        "port_a": "RE0003",
        "port_b": "RE0017",
        "first_day": first_day,
        "period": 10,
        "sail_days": 4,
        "handle_days": 1,
        "capacity": 60,
        "rate_per_size_day": 0.02,
    }


func _snap_step(l, label: String, op: String, res: Dictionary) -> Dictionary:
    return {"label": label, "op": op, "res": res.duplicate(true), "state": l.get_state_view()}


func _restore_via_mode(cfg: Dictionary, sp: Dictionary, use_bytes: bool, label: String):
    var target: Variant = sp
    if use_bytes:
        var raw: PackedByteArray = var_to_bytes(sp)
        _eq(raw.size() > 0, label + " var_to_bytes non-empty")
        var decoded: Variant = bytes_to_var(raw)
        _eq(typeof(decoded) == TYPE_DICTIONARY, label + " bytes_to_var returns Dictionary")
        if typeof(decoded) == TYPE_DICTIONARY:
            var dd: Dictionary = decoded
            _eq(typeof(dd.get("schema_version")) == TYPE_INT and int(dd.get("schema_version")) == 2, label + " schema_version=2 TYPE_INT")
            if typeof(dd.get("state")) == TYPE_DICTIONARY:
                var dst: Dictionary = dd["state"]
                _eq(typeof(dst.get("version")) == TYPE_INT, label + " version TYPE_INT")
                _eq(typeof(dst.get("day")) == TYPE_INT, label + " day TYPE_INT")
                if typeof(dst.get("sea")) == TYPE_DICTIONARY:
                    _eq(typeof(dst["sea"].get("last_morning_day")) == TYPE_INT, label + " last_morning_day TYPE_INT")
                    _eq(typeof(dst["sea"].get("next_sea_seq")) == TYPE_INT, label + " next_sea_seq TYPE_INT")
        target = decoded
    var restored = Ledger.new()
    var rr: Dictionary = restored.restore_snapshot(target, cfg)
    _eq(rr.ok, label + " restore ok (" + String(rr.get("reason", "")) + ")")
    return restored


func _verify_invariants(l, label: String) -> void:
    var v: Dictionary = l.verify_ledger()
    _eq(v.ok, label + " verify_ledger ok (" + String(v.get("reason", "")) + ")")


func _test_s01_empty_schedule() -> void:
    var cfg := {
        "day": D - 1,
        "locations": ["RE0003", "RE0017"],
        "routes": [],
        "sea": _sea_cfg_base(D),
        "products": {"PR036": {"size": 3}},
        "owners": {"A": 10.0},
        "carriers": {},
        "lots": [],
    }
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "S01 configure ok")
    var steps := []
    var ver := 0
    var dep_days := []
    var arr_days := []
    for day in range(D, D + 21):
        var r: Dictionary = l.advance_morning("s1-m-%d" % day, ver, day)
        _eq(r.ok, "S01 morning day=%d ok" % day)
        ver = int(r.version)
        steps.append(_snap_step(l, "d%d" % day, "advance_morning", r))
        for d_ev in r.departed:
            dep_days.append(int(d_ev.depart_day))
        for a_ev in r.arrived:
            arr_days.append(int(a_ev.arrival_day))
        _verify_invariants(l, "S01 day=%d" % day)
    _eq(dep_days == [10, 15, 20, 25, 30], "S01 depart days match")
    _eq(arr_days == [14, 19, 24, 29], "S01 arrival days match")
    _eq(absf(l.get_sea_owner_cash()) <= EPS and absf(l.get_owner_cash("A") - 10.0) <= EPS, "S01 empty sailings free")

    # Non-mutating query check (external mutation of returned dicts/arrays)
    var before_q: Dictionary = l.get_state_view()
    var sched: Dictionary = l.get_schedule_view(10, 6)
    sched["sailings"][0]["depart_day"] = 999
    sched["sailings"].clear()
    var pv: Dictionary = l.get_port_preview("RE0017", 14)
    pv["total_qty"] = 999
    var sails: Array = l.get_sea_sailings()
    sails[0]["total_fee"] = 999.0
    _eq(l.get_state_view() == before_q, "S01 queries non-mutating")

    # Reject date reversal, skip, duplicate morning with new op_id; allow idempotent resend
    _eq(not l.advance_morning("s1-rev", ver, 29).ok, "S01 reject date reversal")
    _eq(not l.advance_morning("s1-skip", ver, 32).ok, "S01 reject skipped day")
    _eq(not l.advance_morning("s1-dup-newop", ver, 30).ok, "S01 reject duplicate morning day")
    var rep: Dictionary = l.advance_morning("s1-m-30", ver - 1, 30)
    _eq(rep.ok and bool(rep.replayed), "S01 idempotent morning replay")
    _eq(l.get_state_view() == before_q, "S01 state untouched after rejects/replay")

    _traces["S01"] = {"initial_config": cfg, "steps": steps}
    print("S01 PASS")


func _test_s02_outbound_to_land() -> void:
    var cfg := {
        "day": D - 1,
        "locations": ["RE0003", "RE0017", "RE0016"],
        "routes": [{"from": "RE0017", "to": "RE0016", "days": 2}],
        "sea": _sea_cfg_base(D),
        "products": {"PR036": {"size": 3}},
        "owners": {"A": 20.0},
        "carriers": {"X": {"cash": 0.0, "capacity": 12, "external_load": 0}},
        "lots": [{
            "lot_id": "S2-FE", "mode": "sea", "owner": "A", "pid": "PR036",
            "qty": 2, "cost_total": 84.0, "paid_freight": 0.0,
            "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003",
            "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1,
        }],
    }
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "S02 configure ok")
    var steps := []
    var ver := 0
    var dep: Dictionary = l.deposit_sea("s2-dep", ver, 9, "A", "S2-FE", 2)
    _eq(dep.ok, "S02 deposit_sea day 9 ok")
    ver = int(dep.version)
    steps.append(_snap_step(l, "dep9", "deposit_sea", dep))
    _eq(l.get_sellable_qty("A", "RE0003", "PR036") == 0, "S02 sellable=0 after deposit")

    for day in range(10, 16):
        var r: Dictionary = l.advance_morning("s2-m-%d" % day, ver, day)
        _eq(r.ok, "S02 morning day=%d ok" % day)
        ver = int(r.version)
        steps.append(_snap_step(l, "d%d" % day, "advance_morning", r))
        _verify_invariants(l, "S02 day=%d" % day)
        if day <= 13:
            var pv_h: Dictionary = l.get_port_preview("RE0017", day)
            _eq(not bool(pv_h.preview_visible) and int(pv_h.total_qty) == 0, "S02 hidden preview day=%d" % day)
            _eq(int(l.get_land_wait_summary("RE0017", day).total_qty) == 0, "S02 no land post day=%d" % day)
        elif day == 14:
            var pv14: Dictionary = l.get_port_preview("RE0017", 14)
            _eq(bool(pv14.preview_visible) and int(pv14.total_qty) == 2 and bool(pv14.items[0].will_post_land), "S02 preview=2 on day 14")
            _eq(int(l.get_land_wait_summary("RE0017", 14).total_qty) == 0, "S02 open=0 on day 14")
            _eq(not l.accept("s2-early", ver, 14, "X", "POST-000001", 1).ok, "S02 reject early accept on day 14")
        elif day == 15:
            _eq(not bool(l.get_port_preview("RE0017", 15).preview_visible), "S02 preview cleared day 15")
            var lw15: Dictionary = l.get_land_wait_summary("RE0017", 15)
            _eq(int(lw15.total_qty) == 2 and int(lw15.items[0].wait_days) == 0, "S02 land open=2 wait=0 day 15")

    _eq(absf(l.get_sea_owner_cash() - 0.48) <= EPS and absf(l.get_owner_cash("A") - 19.52) <= EPS, "S02 sea charge 0.48G")
    var post_id: String = String(l.get_land_wait_summary("RE0017", 15).items[0].post_id)
    var acc: Dictionary = l.accept("s2-acc", ver, 15, "X", post_id, 2)
    _eq(acc.ok and absf(float(acc.total_reward) - 6.0) <= EPS, "S02 accept 2 reward=6.0G")
    ver = int(acc.version)
    steps.append(_snap_step(l, "acc15", "accept", acc))
    var ld: Dictionary = l.depart("s2-ldep", ver, 15, "X", acc.trip_id)
    _eq(ld.ok, "S02 land depart day 15 ok")
    ver = int(ld.version)
    steps.append(_snap_step(l, "ldep15", "depart", ld))
    for day in [16, 17]:
        var mr: Dictionary = l.advance_morning("s2-m-%d" % day, ver, day)
        _eq(mr.ok, "S02 morning day=%d ok" % day)
        ver = int(mr.version)
        steps.append(_snap_step(l, "d%d" % day, "advance_morning", mr))
    var dl: Dictionary = l.deliver("s2-ldel", ver, 17, "X", acc.contract_id, "RE0016")
    _eq(dl.ok, "S02 land deliver day 17 ok")
    steps.append(_snap_step(l, "ldel17", "deliver", dl))
    _verify_invariants(l, "S02 final")
    _eq(absf(l.get_owner_cash("A") - 13.52) <= EPS and absf(l.get_carrier_cash("X") - 6.0) <= EPS and absf(l.get_sea_owner_cash() - 0.48) <= EPS, "S02 final balances")
    var loc: Dictionary = l.get_location_summary("PR036")
    _eq(int(loc.total_qty) == 2 and absf(float(loc.total_cost) - 84.0) <= EPS and absf(float(loc.total_paid_freight) - 6.48) <= EPS, "S02 conservation cost=84 freight=6.48")
    _eq(l.get_sellable_qty("A", "RE0016", "PR036") == 2, "S02 sellable at RE0016 = 2")

    _traces["S02"] = {"initial_config": cfg, "steps": steps}
    print("S02 PASS")


func _test_s03_return_trip() -> void:
    var cfg := {
        "day": D - 1,
        "locations": ["RE0003", "RE0017"],
        "routes": [],
        "sea": _sea_cfg_base(D),
        "products": {"PR020": {"size": 3}},
        "owners": {"A": 10.0},
        "carriers": {},
        "lots": [
            {"lot_id": "S3-T1", "mode": "sea", "owner": "A", "pid": "PR020", "qty": 1, "cost_total": 48.0, "paid_freight": 0.0, "location": "RE0017", "origin": "RE0017", "sea_port": "RE0017", "sea_dest": "RE0003", "destination": "RE0003", "available_day": D - 1},
            {"lot_id": "S3-T2", "mode": "sea", "owner": "A", "pid": "PR020", "qty": 1, "cost_total": 48.0, "paid_freight": 0.0, "location": "RE0017", "origin": "RE0017", "sea_port": "RE0017", "sea_dest": "RE0003", "destination": "RE0003", "available_day": D - 1},
        ],
    }
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "S03 configure ok")
    var steps := []
    var ver := 0
    for day in range(10, 31):
        var r: Dictionary = l.advance_morning("s3-m-%d" % day, ver, day)
        _eq(r.ok, "S03 morning day=%d ok" % day)
        ver = int(r.version)
        steps.append(_snap_step(l, "d%d" % day, "advance_morning", r))
        if day == 14:
            var d1: Dictionary = l.deposit_sea("s3-d1", ver, 14, "A", "S3-T1", 1)
            _eq(d1.ok, "S03 deposit T1 day 14 ok")
            ver = int(d1.version)
            steps.append(_snap_step(l, "d1", "deposit_sea", d1))
        elif day == 15:
            # Deposited AFTER morning 15 -> must miss day 15 sailing!
            var d2: Dictionary = l.deposit_sea("s3-d2", ver, 15, "A", "S3-T2", 1)
            _eq(d2.ok, "S03 deposit T2 day 15 ok")
            ver = int(d2.version)
            steps.append(_snap_step(l, "d2", "deposit_sea", d2))
            _eq(int(l.get_sea_wait_queue("RE0017", 15).total_qty) == 1, "S03 T2 waits at RE0017 day 15")
        elif day == 19:
            _eq(bool(l.get_port_preview("RE0003", 19).preview_visible) and int(l.get_port_preview("RE0003", 19).total_qty) == 1, "S03 T1 handling preview day 19")
        elif day == 20:
            _eq(l.get_sellable_qty("A", "RE0003", "PR020") == 1, "S03 T1 delivered Pilton day 20")
            _eq(int(l.get_land_wait_summary("RE0003", 20).total_qty) == 0, "S03 no land post on return trip")
            _eq(int(l.get_sea_wait_queue("RE0017", 20).total_qty) == 1, "S03 T2 still waiting day 20")
        elif day == 25:
            _eq(int(l.get_sea_wait_queue("RE0017", 25).total_qty) == 0, "S03 T2 sailed day 25")
        elif day == 30:
            _eq(l.get_sellable_qty("A", "RE0003", "PR020") == 2, "S03 T2 delivered Pilton day 30")
        _verify_invariants(l, "S03 day=%d" % day)
    _eq(absf(l.get_sea_owner_cash() - 0.48) <= EPS and absf(l.get_owner_cash("A") - 9.52) <= EPS, "S03 both charged 0.24G each")
    _eq(int(l.get_land_wait_summary().total_qty) == 0, "S03 zero land posts created")

    _traces["S03"] = {"initial_config": cfg, "steps": steps}
    print("S03 PASS")


func _test_s04_stowage_and_limits() -> void:
    # Case A: A=15 (size 3), B=8 (size 3) -> sailing 10 loads A=15 + B=5 (B leftover 3).
    # Day 11 A deposits 20 -> sailing 20 loads B leftover 3 FIRST + A=17 (A leftover 3).
    var cfg := {
        "day": D - 1,
        "locations": ["RE0003", "RE0017", "RE0016"],
        "routes": [{"from": "RE0017", "to": "RE0016", "days": 2}],
        "sea": _sea_cfg_base(D),
        "products": {"PR036": {"size": 3}, "PR020": {"size": 3}},
        "owners": {"A": 20.0, "B": 20.0},
        "carriers": {},
        "lots": [
            {"lot_id": "S4-A1", "mode": "sea", "owner": "A", "pid": "PR036", "qty": 15, "cost_total": 630.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
            {"lot_id": "S4-B1", "mode": "sea", "owner": "B", "pid": "PR020", "qty": 8, "cost_total": 384.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
            {"lot_id": "S4-A2", "mode": "sea", "owner": "A", "pid": "PR036", "qty": 20, "cost_total": 840.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
        ],
    }
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "S04A configure ok")
    var steps := []
    var ver := 0
    var d1: Dictionary = l.deposit_sea("s4-a1", ver, 9, "A", "S4-A1", 15)
    ver = int(d1.version)
    steps.append(_snap_step(l, "a1", "deposit_sea", d1))
    var d2: Dictionary = l.deposit_sea("s4-b1", ver, 9, "B", "S4-B1", 8)
    ver = int(d2.version)
    steps.append(_snap_step(l, "b1", "deposit_sea", d2))

    for day in range(10, 21):
        var r: Dictionary = l.advance_morning("s4-m-%d" % day, ver, day)
        _eq(r.ok, "S04A morning day=%d ok" % day)
        ver = int(r.version)
        steps.append(_snap_step(l, "d%d" % day, "advance_morning", r))
        if day == 10:
            _eq(absf(l.get_owner_cash("A") - 16.40) <= EPS and absf(l.get_owner_cash("B") - 18.80) <= EPS, "S04A day 10 charges A=3.60 B=1.20")
            var wq: Dictionary = l.get_sea_wait_queue("RE0003", 10)
            _eq(int(wq.total_qty) == 3 and String(wq.items[0].lot_id) == "S4-B1" and absf(float(wq.items[0].paid_freight)) <= EPS and int(wq.items[0].sea_seq) == 2, "S04A B leftover=3 uncharged keeps seq=2")
        elif day == 11:
            var d3: Dictionary = l.deposit_sea("s4-a2", ver, 11, "A", "S4-A2", 20)
            ver = int(d3.version)
            steps.append(_snap_step(l, "a2", "deposit_sea", d3))
        elif day == 20:
            var s20: Dictionary = l.get_sea_sailings()[2]
            _eq(String(s20.sail_key) == "RE0003->RE0017@20" and int(s20.load_units) == 60, "S04A day 20 full load=60")
            _eq(String(s20.loaded_items[0].lot_id) == "S4-B1" and int(s20.loaded_items[0].qty) == 3, "S04A B leftover 3 loaded first")
            _eq(String(s20.loaded_items[1].lot_id) == "S4-A2" and int(s20.loaded_items[1].qty) == 17, "S04A A2 loaded 17")
            _eq(absf(float(s20.charges_by_owner["B"]) - 0.72) <= EPS and absf(float(s20.charges_by_owner["A"]) - 4.08) <= EPS, "S04A day 20 charges B=0.72 A=4.08")
        _verify_invariants(l, "S04A day=%d" % day)
    _traces["S04A"] = {"initial_config": cfg, "steps": steps}

    # Case B: skip-over fit (55 + [8, 3, 1] -> loads 55 + 3 + 1 = 59, leaves 8)
    var cfg_b := {
        "day": D - 1,
        "locations": ["RE0003", "RE0017"],
        "routes": [],
        "sea": _sea_cfg_base(D),
        "products": {"P55": {"size": 55}, "P8": {"size": 8}, "P3": {"size": 3}, "P1": {"size": 1}, "P60": {"size": 60}, "P61": {"size": 61}},
        "owners": {"A": 20.0},
        "carriers": {},
        "lots": [
            {"lot_id": "L55", "mode": "sea", "owner": "A", "pid": "P55", "qty": 1, "cost_total": 10.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0017", "available_day": D - 1},
            {"lot_id": "L8", "mode": "sea", "owner": "A", "pid": "P8", "qty": 1, "cost_total": 10.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0017", "available_day": D - 1},
            {"lot_id": "L3", "mode": "sea", "owner": "A", "pid": "P3", "qty": 1, "cost_total": 10.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0017", "available_day": D - 1},
            {"lot_id": "L1", "mode": "sea", "owner": "A", "pid": "P1", "qty": 1, "cost_total": 10.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0017", "available_day": D - 1},
            {"lot_id": "L61", "mode": "sea", "owner": "A", "pid": "P61", "qty": 1, "cost_total": 10.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0017", "available_day": D - 1},
        ],
    }
    var lb = Ledger.new()
    _eq(lb.configure(cfg_b).ok, "S04B configure ok")
    var vb := 0
    for lid in ["L55", "L8", "L3", "L1"]:
        var dr: Dictionary = lb.deposit_sea("s4b-" + lid, vb, 9, "A", lid, 1)
        _eq(dr.ok, "S04B deposit " + lid)
        vb = int(dr.version)
    # Rejections: size 61, qty 0, float qty, wrong owner, land deposit on sea lot, double deposit
    _eq(not lb.deposit_sea("s4b-61", vb, 9, "A", "L61", 1).ok, "S04B reject size 61")
    _eq(not lb.deposit_sea("s4b-q0", vb, 9, "A", "L61", 0).ok, "S04B reject qty 0")
    _eq(not lb.deposit_sea("s4b-qf", vb, 9, "A", "L61", 1.0).ok, "S04B reject float qty")
    _eq(not lb.deposit_sea("s4b-ow", vb, 9, "B", "L61", 1).ok, "S04B reject wrong owner")
    _eq(not lb.deposit("s4b-land", vb, 9, "A", "L61", 1).ok, "S04B reject land deposit on sea lot")
    _eq(not lb.deposit_sea("s4b-dup", vb, 9, "A", "L55", 1).ok, "S04B reject double deposit")
    var mb: Dictionary = lb.advance_morning("s4b-m10", vb, 10)
    _eq(mb.ok and int(mb.departed[0].load_units) == 59, "S04B load=59 (skip 8, take 3 & 1)")
    var wqb: Dictionary = lb.get_sea_wait_queue("RE0003", 10)
    _eq(int(wqb.total_qty) == 1 and String(wqb.items[0].lot_id) == "L8", "S04B only L8 left behind")
    _verify_invariants(lb, "S04B")

    # Case C: single size-60 unit succeeds with max fee 4.80G; unsupported sea route rejected
    var cfg_c := {
        "day": D - 1,
        "locations": ["RE0003", "RE0017"],
        "routes": [],
        "sea": _sea_cfg_base(D),
        "products": {"P60": {"size": 60}},
        "owners": {"A": 10.0},
        "carriers": {},
        "lots": [{"lot_id": "L60", "mode": "sea", "owner": "A", "pid": "P60", "qty": 1, "cost_total": 10.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0017", "available_day": D - 1}],
    }
    var lc = Ledger.new()
    _eq(lc.configure(cfg_c).ok, "S04C configure ok")
    var d60: Dictionary = lc.deposit_sea("s4c-d", 0, 9, "A", "L60", 1)
    var m60: Dictionary = lc.advance_morning("s4c-m10", int(d60.version), 10)
    _eq(m60.ok and int(m60.departed[0].load_units) == 60 and absf(float(m60.departed[0].total_fee) - 4.80) <= EPS, "S04C size 60 max fee 4.80G")
    var bad_cfg_route := cfg_c.duplicate(true)
    bad_cfg_route["sea"]["port_b"] = "RE0016"
    bad_cfg_route["locations"] = ["RE0003", "RE0016"]
    var lbad = Ledger.new()
    _eq(not lbad.configure(bad_cfg_route).ok, "S04C reject unsupported sea route")
    print("S04 PASS")


func _test_s05_deficit_rules() -> void:
    # Case A: A=0.0 -> -0.72G, C=0.10 -> -0.62G, day 15 free posting succeeds & new paid accept rejected,
    # day 20 A skipped (rank kept, uncharged) while B loads.
    var cfg := {
        "day": D - 1,
        "locations": ["RE0003", "RE0017", "RE0016"],
        "routes": [{"from": "RE0017", "to": "RE0016", "days": 2}],
        "sea": _sea_cfg_base(D),
        "products": {"PR036": {"size": 3}},
        "owners": {"A": 0.0, "B": 10.0, "C": 0.10},
        "carriers": {"X": {"cash": 0.0, "capacity": 12, "external_load": 0}},
        "lots": [
            {"lot_id": "S5-A1", "mode": "sea", "owner": "A", "pid": "PR036", "qty": 1, "cost_total": 42.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
            {"lot_id": "S5-A2", "mode": "sea", "owner": "A", "pid": "PR036", "qty": 2, "cost_total": 84.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
            {"lot_id": "S5-A3", "mode": "sea", "owner": "A", "pid": "PR036", "qty": 1, "cost_total": 42.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
            {"lot_id": "S5-B1", "mode": "sea", "owner": "B", "pid": "PR036", "qty": 1, "cost_total": 42.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
            {"lot_id": "S5-C1", "mode": "sea", "owner": "C", "pid": "PR036", "qty": 1, "cost_total": 42.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
            {"lot_id": "S5-C2", "mode": "sea", "owner": "C", "pid": "PR036", "qty": 2, "cost_total": 84.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
        ],
    }
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "S05A configure ok")
    var steps := []
    var ver := 0
    for pair in [["s5-a1", "A", "S5-A1", 1], ["s5-a2", "A", "S5-A2", 2], ["s5-c1", "C", "S5-C1", 1], ["s5-c2", "C", "S5-C2", 2]]:
        var dr: Dictionary = l.deposit_sea(pair[0], ver, 9, pair[1], pair[2], pair[3])
        _eq(dr.ok, "S05A dep " + String(pair[0]))
        ver = int(dr.version)
        steps.append(_snap_step(l, String(pair[0]), "deposit_sea", dr))

    for day in range(10, 21):
        var r: Dictionary = l.advance_morning("s5-m-%d" % day, ver, day)
        _eq(r.ok, "S05A morning day=%d ok" % day)
        ver = int(r.version)
        steps.append(_snap_step(l, "d%d" % day, "advance_morning", r))
        if day == 10:
            _eq(absf(l.get_owner_cash("A") - (-0.72)) <= EPS, "S05A A=-0.72G")
            _eq(absf(l.get_owner_cash("C") - (-0.62)) <= EPS, "S05A C=-0.62G")
            _eq(absf(l.get_sea_owner_cash() - 1.44) <= EPS, "S05A sea_owner=1.44G")
        elif day == 11:
            var da3: Dictionary = l.deposit_sea("s5-a3", ver, 11, "A", "S5-A3", 1)
            ver = int(da3.version)
            steps.append(_snap_step(l, "a3", "deposit_sea", da3))
            var db1: Dictionary = l.deposit_sea("s5-b1", ver, 11, "B", "S5-B1", 1)
            ver = int(db1.version)
            steps.append(_snap_step(l, "b1", "deposit_sea", db1))
        elif day == 15:
            var lw: Dictionary = l.get_land_wait_summary("RE0017", 15)
            _eq(int(lw.total_qty) == 6, "S05A free posting ok despite deficit")
            var a_post := ""
            for row in lw.items:
                if String(row.owner) == "A":
                    a_post = String(row.post_id)
                    break
            _eq(not a_post.is_empty(), "S05A A post exists")
            var bad_acc: Dictionary = l.accept("s5-bad-acc", ver, 15, "X", a_post, 1)
            _eq(not bad_acc.ok and String(bad_acc.reason) == "insufficient_owner_cash", "S05A reject new paid accept while negative")
        elif day == 20:
            var s20: Dictionary = l.get_sea_sailings()[2]
            _eq(s20.loaded_items.size() == 1 and String(s20.loaded_items[0].owner) == "B", "S05A only B boarded day 20")
            _eq(s20.skipped_items.size() == 1 and String(s20.skipped_items[0].owner) == "A" and String(s20.skipped_items[0].reason) == "owner_negative_cash", "S05A A skipped for negative cash")
            var wq: Dictionary = l.get_sea_wait_queue("RE0003", 20)
            _eq(int(wq.total_qty) == 1 and String(wq.items[0].lot_id) == "S5-A3" and int(wq.items[0].sea_seq) == 5, "S05A A3 kept rank uncharged")
        _verify_invariants(l, "S05A day=%d" % day)
    _traces["S05A"] = {"initial_config": cfg, "steps": steps}

    # Case B: Land escrow placed BEFORE sea deficit still departs & delivers normally
    var cfg_b := {
        "day": D - 1,
        "locations": ["RE0003", "RE0017", "RE0016"],
        "routes": [{"from": "RE0017", "to": "RE0016", "days": 2}],
        "sea": _sea_cfg_base(D),
        "products": {"PR036": {"size": 3}},
        "owners": {"D": 6.0},
        "carriers": {"X": {"cash": 0.0, "capacity": 12, "external_load": 0}},
        "lots": [
            {"lot_id": "S5B-LAND", "mode": "land", "owner": "D", "pid": "PR036", "qty": 2, "cost_total": 84.0, "paid_freight": 0.0, "location": "RE0017", "origin": "RE0017", "port": "RE0017", "destination": "RE0016", "available_day": D - 1},
            {"lot_id": "S5B-SEA", "mode": "sea", "owner": "D", "pid": "PR036", "qty": 1, "cost_total": 42.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
        ],
    }
    var lb = Ledger.new()
    _eq(lb.configure(cfg_b).ok, "S05B configure ok")
    var dl1: Dictionary = lb.deposit("s5b-dl", 0, 9, "D", "S5B-LAND", 2, 9)
    var ac1: Dictionary = lb.accept("s5b-ac", int(dl1.version), 9, "X", dl1.post_id, 2)
    var ds1: Dictionary = lb.deposit_sea("s5b-ds", int(ac1.version), 9, "D", "S5B-SEA", 1)
    var m10: Dictionary = lb.advance_morning("s5b-m10", int(ds1.version), 10)
    _eq(m10.ok and absf(lb.get_owner_cash("D") - (-0.24)) <= EPS and absf(lb.get_escrow_total() - 6.0) <= EPS, "S05B D=-0.24 escrow=6.0")
    var ld1: Dictionary = lb.depart("s5b-dep", int(m10.version), 10, "X", ac1.trip_id)
    _eq(ld1.ok, "S05B committed land contract departs during deficit")
    var vb := int(ld1.version)
    for day in [11, 12]:
        var mr: Dictionary = lb.advance_morning("s5b-m-%d" % day, vb, day)
        _eq(mr.ok, "S05B morning day=%d ok" % day)
        vb = int(mr.version)
    var ldel: Dictionary = lb.deliver("s5b-del", vb, 12, "X", ac1.contract_id, "RE0016")
    _eq(ldel.ok and absf(lb.get_carrier_cash("X") - 6.0) <= EPS and absf(lb.get_escrow_total()) <= EPS, "S05B committed land contract delivers during deficit")
    _verify_invariants(lb, "S05B")

    # Case C: reject negative initial owner cash
    var cfg_neg := cfg_b.duplicate(true)
    cfg_neg["owners"]["D"] = -1.0
    var lneg = Ledger.new()
    _eq(not lneg.configure(cfg_neg).ok, "S05C reject negative initial cash")
    print("S05 PASS")


func _test_s06_merge_and_wait_days() -> void:
    var cfg := {
        "day": D - 1,
        "locations": ["RE0003", "RE0017", "RE0016"],
        "routes": [{"from": "RE0017", "to": "RE0016", "days": 2}],
        "sea": _sea_cfg_base(D),
        "products": {"PR036": {"size": 3}, "PR020": {"size": 3}},
        "owners": {"A": 30.0, "B": 30.0},
        "carriers": {"X": {"cash": 0.0, "capacity": 12, "external_load": 0}},
        "lots": [
            {"lot_id": "S6-A1", "mode": "sea", "owner": "A", "pid": "PR036", "qty": 1, "cost_total": 42.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
            {"lot_id": "S6-A2", "mode": "sea", "owner": "A", "pid": "PR036", "qty": 2, "cost_total": 84.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
            {"lot_id": "S6-B1", "mode": "sea", "owner": "B", "pid": "PR036", "qty": 1, "cost_total": 42.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
        ],
    }
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "S06 configure ok")
    var steps := []
    var ver := 0
    var d1: Dictionary = l.deposit_sea("s6-a1", ver, 9, "A", "S6-A1", 1)
    ver = int(d1.version)
    steps.append(_snap_step(l, "a1", "deposit_sea", d1))
    var db1: Dictionary = l.deposit_sea("s6-b1", ver, 9, "B", "S6-B1", 1)
    ver = int(db1.version)
    steps.append(_snap_step(l, "b1", "deposit_sea", db1))
    var post_a := ""
    for day in range(10, 26):
        var r: Dictionary = l.advance_morning("s6-m-%d" % day, ver, day)
        _eq(r.ok, "S06 morning day=%d ok" % day)
        ver = int(r.version)
        steps.append(_snap_step(l, "d%d" % day, "advance_morning", r))
        if day == 15:
            var lw15: Dictionary = l.get_land_wait_summary("RE0017", 15)
            _eq(int(lw15.total_qty) == 2, "S06 A1+B1 open day 15")
            for row in lw15.items:
                if String(row.owner) == "A":
                    post_a = String(row.post_id)
        elif day == 19:
            var d2: Dictionary = l.deposit_sea("s6-a2", ver, 19, "A", "S6-A2", 2)
            ver = int(d2.version)
            steps.append(_snap_step(l, "a2", "deposit_sea", d2))
        elif day == 24:
            var pv24: Dictionary = l.get_port_preview("RE0017", 24)
            _eq(bool(pv24.preview_visible) and int(pv24.total_qty) == 2, "S06 preview shows new 2 day 24")
            var qa24: Dictionary = l.get_post_quote(post_a, 24)
            _eq(int(qa24.open_qty) == 1, "S06 only old 1 open day 24")
        elif day == 25:
            var qa25: Dictionary = l.get_post_quote(post_a, 25, "X", 3)
            _eq(int(qa25.open_qty) == 3 and absf(float(qa25.delta_reward) - 7.5) <= EPS, "S06 merged open=3 quote=7.5G day 25")
            var lw25: Dictionary = l.get_land_wait_summary("RE0017", 25)
            var a_rows := []
            for row in lw25.items:
                if String(row.owner) == "A":
                    a_rows.append(row)
            _eq(a_rows.size() == 2 and int(a_rows[0].wait_days) == 10 and int(a_rows[1].wait_days) == 0, "S06 wait days old=10 new=0")
        _verify_invariants(l, "S06 day=%d" % day)
    # Partial accept 1 takes OLD item (S6-A1) first, leaving S6-A2 (wait_days=0)
    var acc1: Dictionary = l.accept("s6-acc1", ver, 25, "X", post_a, 1)
    _eq(acc1.ok, "S06 partial accept 1 ok")
    steps.append(_snap_step(l, "acc1", "accept", acc1))
    var lw_after: Dictionary = l.get_land_wait_summary("RE0017", 25)
    var rem_a := []
    for row in lw_after.items:
        if String(row.owner) == "A":
            rem_a.append(row)
    _eq(rem_a.size() == 1 and String(rem_a[0].lot_id) == "S6-A2" and int(rem_a[0].wait_days) == 0, "S06 old item consumed first, new remains")
    _verify_invariants(l, "S06 final")

    _traces["S06"] = {"initial_config": cfg, "steps": steps}
    print("S06 PASS")


func _test_s07_atomicity() -> void:
    var cfg := {
        "day": D - 1,
        "locations": ["RE0003", "RE0017", "RE0016"],
        "routes": [{"from": "RE0017", "to": "RE0016", "days": 2}],
        "sea": _sea_cfg_base(D),
        "products": {"PR036": {"size": 3}},
        "owners": {"A": 20.0},
        "carriers": {"X": {"cash": 0.0, "capacity": 12, "external_load": 0}},
        "lots": [{"lot_id": "S7-FE", "mode": "sea", "owner": "A", "pid": "PR036", "qty": 2, "cost_total": 84.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1}],
    }
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "S07 configure ok")
    var d_pre: Dictionary = l.get_state_view()
    _eq(not l.deposit_sea("s7-d", 0, 9, "A", "S7-FE", 2, "replan_fail").ok, "S07 deposit fault rejected")
    _eq(l.get_state_view() == d_pre, "S07 deposit fault state exact")
    var dep: Dictionary = l.deposit_sea("s7-d", 0, 9, "A", "S7-FE", 2)
    _eq(dep.ok, "S07 deposit retry ok")
    var ver := int(dep.version)

    # Departure faults: after_stowage, after_charge, after_post_before_commit
    var pre10: Dictionary = l.get_state_view()
    for f in ["after_stowage", "after_charge", "after_post_before_commit", "replan_fail"]:
        _eq(not l.advance_morning("s7-m10", ver, 10, f).ok, "S07 m10 fault " + f)
        _eq(l.get_state_view() == pre10, "S07 m10 state exact after " + f)
    var m10: Dictionary = l.advance_morning("s7-m10", ver, 10)
    _eq(m10.ok, "S07 m10 retry ok")
    ver = int(m10.version)
    var post10: Dictionary = l.get_state_view()
    var rep10: Dictionary = l.advance_morning("s7-m10", ver - 1, 10)
    _eq(rep10.ok and bool(rep10.replayed) and l.get_state_view() == post10, "S07 m10 replay idempotent")
    _eq(not l.advance_morning("s7-m10", ver, 11).ok, "S07 op_id conflict rejected")
    _eq(not l.advance_morning("s7-m10-dup", ver, 10).ok, "S07 duplicate sailing via new op_id rejected")
    _eq(not l.advance_morning("s7-m11-stale", ver - 1, 11).ok, "S07 stale version rejected")

    for day in range(11, 15):
        var mr: Dictionary = l.advance_morning("s7-m-%d" % day, ver, day)
        _eq(mr.ok, "S07 morning day=%d ok" % day)
        ver = int(mr.version)

    # Release faults on day 15: after_handling_before_post, after_post_before_commit
    var pre15: Dictionary = l.get_state_view()
    for f in ["after_handling_before_post", "after_post_before_commit"]:
        _eq(not l.advance_morning("s7-m15", ver, 15, f).ok, "S07 m15 fault " + f)
        _eq(l.get_state_view() == pre15, "S07 m15 state exact after " + f)
    var m15: Dictionary = l.advance_morning("s7-m15", ver, 15)
    _eq(m15.ok and int(l.get_land_wait_summary("RE0017", 15).total_qty) == 2, "S07 m15 retry releases 2")
    _verify_invariants(l, "S07")
    print("S07 PASS")


func _run_s08_scenario(cp: int, use_bytes: bool) -> Dictionary:
    # Owner A starts 0.0 -> day 10 charges 0.72G (deficit), leftover B=3 stays in sea_wait
    var cfg := {
        "day": D - 1,
        "locations": ["RE0003", "RE0017", "RE0016"],
        "routes": [{"from": "RE0017", "to": "RE0016", "days": 2}],
        "sea": _sea_cfg_base(D),
        "products": {"PR036": {"size": 3}, "PR020": {"size": 3}},
        "owners": {"A": 0.0, "B": 20.0},
        "carriers": {"X": {"cash": 0.0, "capacity": 12, "external_load": 0}},
        "lots": [
            {"lot_id": "S8-A", "mode": "sea", "owner": "A", "pid": "PR036", "qty": 3, "cost_total": 126.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
            {"lot_id": "S8-B", "mode": "sea", "owner": "B", "pid": "PR020", "qty": 20, "cost_total": 960.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
        ],
    }
    var l = Ledger.new()
    l.configure(cfg)
    var results := []
    var ver := 0
    var d1: Dictionary = l.deposit_sea("s8-da", ver, 9, "A", "S8-A", 3)
    ver = int(d1.version)
    results.append(d1)
    var d2: Dictionary = l.deposit_sea("s8-db", ver, 9, "B", "S8-B", 20)
    ver = int(d2.version)
    results.append(d2)
    if cp == 1:
        l = _restore_via_mode(cfg, l.export_snapshot().snapshot, use_bytes, "S08@1")
    for day in range(10, 16):
        var r: Dictionary = l.advance_morning("s8-m-%d" % day, ver, day)
        ver = int(r.version)
        results.append(r)
        if cp == 2 and day == 10:
            # In transit with B leftover (3) AND A deficit (-0.72G)!
            l = _restore_via_mode(cfg, l.export_snapshot().snapshot, use_bytes, "S08@2")
        elif cp == 3 and day == 14:
            # Handling + preview visible
            l = _restore_via_mode(cfg, l.export_snapshot().snapshot, use_bytes, "S08@3")
        elif cp == 4 and day == 15:
            # Released to land posts
            l = _restore_via_mode(cfg, l.export_snapshot().snapshot, use_bytes, "S08@4")
    var b_post := ""
    for row in l.get_land_wait_summary("RE0017", 15).items:
        if String(row.owner) == "B":
            b_post = String(row.post_id)
            break
    var acc: Dictionary = l.accept("s8-acc", ver, 15, "X", b_post, 2)
    ver = int(acc.version)
    results.append(acc)
    if cp == 5:
        # Partial land accept while A stays in deficit
        l = _restore_via_mode(cfg, l.export_snapshot().snapshot, use_bytes, "S08@5")
    var ldep: Dictionary = l.depart("s8-ldep", ver, 15, "X", acc.trip_id)
    ver = int(ldep.version)
    results.append(ldep)
    for day in [16, 17]:
        var mr: Dictionary = l.advance_morning("s8-m-%d" % day, ver, day)
        ver = int(mr.version)
        results.append(mr)
    var ldel: Dictionary = l.deliver("s8-ldel", ver, 17, "X", acc.contract_id, "RE0016")
    ver = int(ldel.version)
    results.append(ldel)
    if cp == 6:
        # Negative owner cash checkpoint after land delivery
        l = _restore_via_mode(cfg, l.export_snapshot().snapshot, use_bytes, "S08@6")
    return {"results": results, "state": l.get_state_view(), "cfg": cfg, "snap": l.export_snapshot().snapshot}


func _test_s08_restore_and_corruptions() -> void:
    var base := _run_s08_scenario(0, false)
    for cp in [1, 2, 3, 4, 5, 6]:
        var rd := _run_s08_scenario(cp, false)
        _eq(rd.results == base.results and rd.state == base.state, "S08 dict match cp=%d" % cp)
        var rb := _run_s08_scenario(cp, true)
        _eq(rb.results == base.results and rb.state == base.state, "S08 bytes match cp=%d" % cp)

    # Build mid-voyage snapshot (day 14 handling) and completed snapshot (day 17)
    var cfg: Dictionary = base.cfg
    var l_mid = Ledger.new()
    _eq(l_mid.configure(cfg).ok, "S08 mid cfg")
    var v := 0
    v = int(l_mid.deposit_sea("c-da", v, 9, "A", "S8-A", 3).version)
    v = int(l_mid.deposit_sea("c-db", v, 9, "B", "S8-B", 20).version)
    for day in range(10, 15):
        v = int(l_mid.advance_morning("c-m-%d" % day, v, day).version)
    var sp: Dictionary = l_mid.export_snapshot().snapshot
    var live_before: Dictionary = l_mid.get_state_view()
    var sk := "RE0003->RE0017@10"

    var bad_cases := []
    var s1 := sp.duplicate(true)
    s1["state"]["sea"]["sailings"][sk]["depart_day"] = 11
    bad_cases.append(["phase_mismatch", s1])

    var s2 := sp.duplicate(true)
    s2["state"]["sea"]["sailings"][sk]["load_units"] = 61
    bad_cases.append(["over_capacity", s2])

    var s3 := sp.duplicate(true)
    s3["state"]["sea"]["sailings"]["RE0017->RE0003@15"] = s3["state"]["sea"]["sailings"][sk].duplicate(true)
    bad_cases.append(["orphan_sailing", s3])

    var s4 := sp.duplicate(true)
    var iks: Array = s4["state"]["items"].keys()
    var first_a_iid := ""
    var second_a_iid := ""
    for k in iks:
        if String(s4["state"]["items"][k]["lot_id"]) == "S8-A":
            first_a_iid = String(k)
        elif String(s4["state"]["items"][k]["lot_id"]) == "S8-B":
            second_a_iid = String(k)
    s4["state"]["items"][first_a_iid]["branch_id"] = 999
    bad_cases.append(["bad_branch_counter", s4])

    var s5 := sp.duplicate(true)
    s5["state"]["sea"]["sailings"][sk]["loaded_items"][0]["owner"] = "B"
    bad_cases.append(["loaded_owner_swap", s5])

    var s6 := sp.duplicate(true)
    s6["state"]["sea"]["sailings"][sk]["to_port"] = "RE0016"
    bad_cases.append(["bad_sailing_route", s6])

    var s7 := sp.duplicate(true)
    var li0: Dictionary = s7["state"]["sea"]["sailings"][sk]["loaded_items"][0]
    var li1: Dictionary = s7["state"]["sea"]["sailings"][sk]["loaded_items"][1]
    s7["state"]["sea"]["sailings"][sk]["loaded_items"] = [li1, li0]
    bad_cases.append(["loaded_seq_out_of_order", s7])

    var s8 := sp.duplicate(true)
    s8["state"]["sea"]["sailings"][sk]["loaded_items"][0]["fee"] = 9.99
    bad_cases.append(["fee_tampered", s8])

    var s9 := sp.duplicate(true)
    s9["state"]["sea"]["owner_cash"] = 99.0
    bad_cases.append(["sea_owner_cash_tampered", s9])

    var s10 := sp.duplicate(true)
    s10["state"]["owners"]["A"] = -5.0
    bad_cases.append(["ungrounded_negative_cash", s10])

    var s11 := sp.duplicate(true)
    s11["state"]["sea"]["sailings"][sk]["state"] = "completed"
    bad_cases.append(["early_completed_state", s11])

    var s12 := sp.duplicate(true)
    s12["state"]["sea"]["last_morning_day"] = 12
    bad_cases.append(["last_morning_day_mismatch", s12])

    var s13 := sp.duplicate(true)
    s13["state"]["sea"] = "not_a_dict"
    bad_cases.append(["bad_sea_state_type", s13])

    var s14 := sp.duplicate(true)
    s14["schema_version"] = 1
    bad_cases.append(["wrong_schema_version_v1_on_v2", s14])

    var s15 := sp.duplicate(true)
    s15["state"]["history"][0]["data"]["deposit_day"] = 10
    s15["state"]["history"][0]["day"] = 10
    s15["state"]["op_log"]["c-da"]["result"]["deposit_day"] = 10
    bad_cases.append(["cutoff_violation_same_day", s15])

    var s16 := sp.duplicate(true)
    s16["state"]["items"][first_a_iid]["state"] = "port_open"
    bad_cases.append(["bad_port_open_transition", s16])

    for pair in bad_cases:
        var rr: Dictionary = l_mid.restore_snapshot(pair[1], cfg)
        _eq(not rr.ok, "S08 reject " + String(pair[0]))
        _eq(l_mid.get_state_view() == live_before, "S08 live state preserved after " + String(pair[0]))

    # Cross-version check: v2 snapshot rejected against v1 land-only config
    var land_cfg := {
        "day": 5,
        "locations": ["RE0017", "RE0016"],
        "routes": [{"from": "RE0017", "to": "RE0016", "days": 2}],
        "products": {"PR036": {"size": 3}},
        "owners": {"A": 10.0},
        "carriers": {"X": {"cash": 0.0, "capacity": 12}},
        "lots": [{"lot_id": "L1", "owner": "A", "pid": "PR036", "qty": 1, "cost_total": 42.0, "location": "RE0017", "origin": "RE0017", "port": "RE0017", "destination": "RE0016", "available_day": 5}],
    }
    var l_cross = Ledger.new()
    _eq(not l_cross.restore_snapshot(sp, land_cfg).ok, "S08 reject v2 snap on v1 config")
    print("S08 PASS (6 checkpoints dict+bytes + ", bad_cases.size() + 1, " corruptions rejected)")


func _test_r1_1_date_progression() -> void:
    # From init_day=9, first_day=10: non-morning ops must NOT jump past unprocessed mornings.
    var cfg := {
        "day": D - 1,
        "locations": ["RE0003", "RE0017", "RE0016"],
        "routes": [{"from": "RE0017", "to": "RE0016", "days": 2}],
        "sea": _sea_cfg_base(D),
        "products": {"PR036": {"size": 3}},
        "owners": {"A": 20.0},
        "carriers": {"X": {"cash": 0.0, "capacity": 12, "external_load": 0}},
        "lots": [
            {"lot_id": "R1-SEA", "mode": "sea", "owner": "A", "pid": "PR036", "qty": 2, "cost_total": 84.0, "paid_freight": 0.0, "location": "RE0003", "origin": "RE0003", "sea_port": "RE0003", "sea_dest": "RE0017", "destination": "RE0016", "available_day": D - 1},
            {"lot_id": "R1-LAND", "mode": "land", "owner": "A", "pid": "PR036", "qty": 2, "cost_total": 84.0, "paid_freight": 0.0, "location": "RE0017", "origin": "RE0017", "port": "RE0017", "destination": "RE0016", "available_day": D - 1},
        ],
    }
    var l = Ledger.new()
    _eq(l.configure(cfg).ok, "R1-1 configure ok")
    var st0: Dictionary = l.get_state_view()

    # Reject deposit_sea and land deposit jumping to day 10 or 11 before morning 10
    for bad_day in [10, 11]:
        var rs: Dictionary = l.deposit_sea("r1-s-%d" % bad_day, 0, bad_day, "A", "R1-SEA", 1)
        _eq(not rs.ok and String(rs.get("reason", "")) == "unprocessed_morning_day", "R1-1 reject deposit_sea day=%d" % bad_day)
        _eq(l.get_state_view() == st0, "R1-1 state preserved after deposit_sea day=%d" % bad_day)
        var rl: Dictionary = l.deposit("r1-l-%d" % bad_day, 0, bad_day, "A", "R1-LAND", 2, bad_day)
        _eq(not rl.ok and String(rl.get("reason", "")) == "unprocessed_morning_day", "R1-1 reject land deposit day=%d" % bad_day)
        _eq(l.get_state_view() == st0, "R1-1 state preserved after land deposit day=%d" % bad_day)

    # Pre-day (day 9) land deposit succeeds; accept/depart/deliver jumping ahead rejected
    var dl: Dictionary = l.deposit("r1-l9", 0, 9, "A", "R1-LAND", 2, 9)
    _eq(dl.ok, "R1-1 land deposit day 9 ok")
    var ver := int(dl.version)
    var st_dl: Dictionary = l.get_state_view()
    var bad_acc: Dictionary = l.accept("r1-a10", ver, 10, "X", dl.post_id, 2)
    _eq(not bad_acc.ok and String(bad_acc.get("reason", "")) == "unprocessed_morning_day" and l.get_state_view() == st_dl, "R1-1 reject accept day 10")
    var acc: Dictionary = l.accept("r1-a9", ver, 9, "X", dl.post_id, 2)
    _eq(acc.ok, "R1-1 accept day 9 ok")
    ver = int(acc.version)
    var st_ac: Dictionary = l.get_state_view()
    var bad_dep: Dictionary = l.depart("r1-dp11", ver, 11, "X", acc.trip_id)
    _eq(not bad_dep.ok and String(bad_dep.get("reason", "")) == "unprocessed_morning_day" and l.get_state_view() == st_ac, "R1-1 reject depart day 11")
    var ldep: Dictionary = l.depart("r1-dp9", ver, 9, "X", acc.trip_id)
    _eq(ldep.ok, "R1-1 depart day 9 ok")
    ver = int(ldep.version)
    var st_dp: Dictionary = l.get_state_view()
    var bad_del: Dictionary = l.deliver("r1-dl11", ver, 11, "X", acc.contract_id, "RE0016")
    _eq(not bad_del.ok and String(bad_del.get("reason", "")) == "unprocessed_morning_day" and l.get_state_view() == st_dp, "R1-1 reject deliver day 11")

    # Pre-day (day 9) deposit_sea succeeds and idempotent replay works
    var ds9: Dictionary = l.deposit_sea("r1-s9", ver, 9, "A", "R1-SEA", 1)
    _eq(ds9.ok, "R1-1 deposit_sea day 9 ok")
    ver = int(ds9.version)
    var st_ds9: Dictionary = l.get_state_view()
    var ds9_rep: Dictionary = l.deposit_sea("r1-s9", ver - 1, 9, "A", "R1-SEA", 1)
    _eq(ds9_rep.ok and bool(ds9_rep.replayed) and l.get_state_view() == st_ds9, "R1-1 deposit_sea day 9 replay ok")

    # Morning 10 proceeds cleanly (NOT deadlocked!)
    var m10: Dictionary = l.advance_morning("r1-m10", ver, 10)
    _eq(m10.ok and int(m10.departed[0].load_units) == 3, "R1-1 morning 10 ok and boards day 9 deposit")
    ver = int(m10.version)
    var st_m10: Dictionary = l.get_state_view()

    # After morning 10: day 11 deposit_sea rejected, day 10 post-morning deposit_sea allowed
    var bad_s11: Dictionary = l.deposit_sea("r1-s11-after10", ver, 11, "A", "R1-SEA", 1)
    _eq(not bad_s11.ok and String(bad_s11.get("reason", "")) == "unprocessed_morning_day" and l.get_state_view() == st_m10, "R1-1 reject deposit_sea day 11 after morning 10")
    var ds10: Dictionary = l.deposit_sea("r1-s10-after10", ver, 10, "A", "R1-SEA", 1)
    _eq(ds10.ok, "R1-1 deposit_sea day 10 after morning 10 ok")
    ver = int(ds10.version)

    # Morning 11 proceeds, deliver(11) succeeds, replay of morning 10 works
    var m11: Dictionary = l.advance_morning("r1-m11", ver, 11)
    _eq(m11.ok, "R1-1 morning 11 ok")
    ver = int(m11.version)
    var del11: Dictionary = l.deliver("r1-dl11-ok", ver, 11, "X", acc.contract_id, "RE0016")
    _eq(del11.ok, "R1-1 deliver day 11 ok after morning 11")
    var m10_rep: Dictionary = l.advance_morning("r1-m10", int(m10.version) - 1, 10)
    _eq(m10_rep.ok and bool(m10_rep.replayed), "R1-1 morning 10 replay ok")
    _verify_invariants(l, "R1-1 final")

    # Reject forged deadlocked snapshots (state.day ahead of last_morning_day, or history op ahead of morning)
    var l_snap = Ledger.new()
    _eq(l_snap.configure(cfg).ok, "R1-1 snap cfg ok")
    var sp_base: Dictionary = l_snap.export_snapshot().snapshot
    var live_snap: Dictionary = l_snap.get_state_view()

    var sp_jump := sp_base.duplicate(true)
    sp_jump["state"]["day"] = 11
    var rj: Dictionary = l_snap.restore_snapshot(sp_jump, cfg)
    _eq(not rj.ok and String(rj.get("reason", "")) == "sea_day_ahead_of_morning" and l_snap.get_state_view() == live_snap, "R1-1 reject snapshot day=11 last_morning=9")

    var sp_jump10 := sp_base.duplicate(true)
    sp_jump10["state"]["day"] = 10
    var rj10: Dictionary = l_snap.restore_snapshot(sp_jump10, cfg)
    _eq(not rj10.ok and String(rj10.get("reason", "")) == "sea_day_ahead_of_morning" and l_snap.get_state_view() == live_snap, "R1-1 reject snapshot day=10 last_morning=9")

    # Same-day init (init_day=10, first_day=10): day 10 deposit allowed (does not board day 10), day 11 rejected
    var cfg_d10 := cfg.duplicate(true)
    cfg_d10["day"] = 10
    cfg_d10["lots"][0]["available_day"] = 10
    cfg_d10["lots"][1]["available_day"] = 10
    var l10 = Ledger.new()
    _eq(l10.configure(cfg_d10).ok, "R1-1 d10 cfg ok")
    _eq(not l10.deposit_sea("r1-d10-bad", 0, 11, "A", "R1-SEA", 1).ok, "R1-1 d10 reject day 11 deposit")
    var d10_ok: Dictionary = l10.deposit_sea("r1-d10-ok", 0, 10, "A", "R1-SEA", 1)
    _eq(d10_ok.ok, "R1-1 d10 allow day 10 deposit")
    var m10_d10: Dictionary = l10.advance_morning("r1-d10-m10", int(d10_ok.version), 10)
    _eq(m10_d10.ok and int(m10_d10.departed[0].load_units) == 0, "R1-1 d10 morning 10 does not board day 10 deposit")
    print("R1-1 PASS (sea/land day jump rejects + pre/post-morning + replay + snapshot rejects)")


var _started := false


func _process(_delta: float) -> bool:
    if _started:
        return false
    _started = true
    var args := OS.get_cmdline_user_args()
    var trace_path := "user://m2_2_traces.json"
    if args.size() >= 1 and not String(args[0]).is_empty():
        trace_path = String(args[0])
    _test_s01_empty_schedule()
    _test_s02_outbound_to_land()
    _test_s03_return_trip()
    _test_s04_stowage_and_limits()
    _test_s05_deficit_rules()
    _test_s06_merge_and_wait_days()
    _test_s07_atomicity()
    _test_s08_restore_and_corruptions()
    _test_r1_1_date_progression()

    var f := FileAccess.open(trace_path, FileAccess.WRITE)
    _eq(f != null, "M2-2 trace open: " + trace_path)
    if f != null:
        f.store_string(JSON.stringify(_traces, "", true, true))
        f.close()
    print("M2-2 TRACE EXPORTED -> ", trace_path)
    if _failures.is_empty():
        print("M2-2 T1+R1 RUNNER PASS (S01-S08+R1-1)")
        quit(0)
    else:
        printerr("M2-2 T1+R1 RUNNER FAIL count=", _failures.size())
        quit(1)
    return true
