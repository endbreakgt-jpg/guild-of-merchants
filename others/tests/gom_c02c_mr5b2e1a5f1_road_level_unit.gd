extends SceneTree

const Config = preload("res://scripts/mr5b_infra_config.gd")
const QueueRule = preload("res://scripts/mr5b_infra_queue.gd")
const Infra = preload("res://scripts/mr5b_infra.gd")
const Plan = preload("res://scripts/mr5b_infra_plan.gd")
const Finance = preload("res://scripts/finance_system.gd")
const Demand = preload("res://scripts/purpose_order_demand.gd")
const Book = preload("res://scripts/purpose_order_book.gd")

const CHANGED_10: Array[String] = [
    "RT11", "RT13", "RT14", "RT16", "RT22", "RT23", "RT24", "RT25", "RT27", "RT30",
]


func _init() -> void:
    call_deferred("run")


func _load_routes_csv() -> Array:
    var out := []
    var f := FileAccess.open("res://data/routes.csv", FileAccess.READ)
    assert(f != null)
    var header := f.get_csv_line()
    var id_idx := header.find("route_id")
    var from_idx := header.find("from")
    var to_idx := header.find("to")
    var days_idx := header.find("days")
    assert(id_idx >= 0 and from_idx >= 0 and to_idx >= 0 and days_idx >= 0)
    while f.get_position() < f.get_length():
        var row := f.get_csv_line()
        if row.size() <= max(max(id_idx, from_idx), max(to_idx, days_idx)):
            continue
        out.append({
            "route_id": row[id_idx],
            "from": row[from_idx],
            "to": row[to_idx],
            "days": int(row[days_idx]),
        })
    return out


func _load_city_ranks() -> Dictionary:
    var out := {}
    var f := FileAccess.open("res://data/economy_v1/cities.csv", FileAccess.READ)
    assert(f != null)
    var header := f.get_csv_line()
    var id_idx := header.find("city_id")
    var rk_idx := header.find("rank_candidate")
    assert(id_idx >= 0 and rk_idx >= 0)
    while f.get_position() < f.get_length():
        var row := f.get_csv_line()
        if row.size() <= max(id_idx, rk_idx):
            continue
        out[row[id_idx]] = int(row[rk_idx])
    return out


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
    var p := "user://5f1_test_" + name
    var f := FileAccess.open(p, FileAccess.WRITE)
    assert(f != null, p)
    f.store_string(content)
    f.close()
    return p


func _csv_text(entries: Array, header := "route_id,level") -> String:
    var lines := [header]
    for item in entries:
        lines.append(str(item[0]) + "," + str(item[1]))
    return "\n".join(lines) + "\n"


func _test_t1a_flags_and_csv() -> void:
    var empty := PackedStringArray([])
    assert(Config.road_level_mode(empty, "infra8", "i7", "dispatch", "goods18") == "city_rank")
    assert(Config.road_level_mode(empty, "infra8", "i7", "arrival", "goods8") == "city_rank")
    assert(Config.road_level_mode(empty, "infra8", "i6", "arrival", "goods8") == "city_rank")
    assert(Config.road_level_mode(empty, "legacy", "i2", "arrival", "goods8") == "city_rank")
    assert(Config.road_level_mode(empty, "adjacent8", "i2", "arrival", "goods8") == "city_rank")
    assert(Config.road_levels_path("city_rank") == "")
    assert(Config.road_levels_path("road10") == Config.PATH_ROAD_LEVELS)

    var ok_args := PackedStringArray(["--mr5b2e1a5f1=road10"])
    assert(Config.road_level_mode(ok_args, "infra8", "i7", "dispatch", "goods18") == "road10")

    var bad := [
        [PackedStringArray(["--mr5b2e1a5f1"]), "infra8", "i7", "dispatch", "goods18"],
        [PackedStringArray(["--mr5b2e1a5f1="]), "infra8", "i7", "dispatch", "goods18"],
        [PackedStringArray(["--mr5b2e1a5f1=city_rank"]), "infra8", "i7", "dispatch", "goods18"],
        [PackedStringArray(["--mr5b2e1a5f1=off"]), "infra8", "i7", "dispatch", "goods18"],
        [PackedStringArray(["--mr5b2e1a5f1=road8"]), "infra8", "i7", "dispatch", "goods18"],
        [PackedStringArray(["--mr5b2e1a5f1=road10", "--mr5b2e1a5f1=road10"]), "infra8", "i7", "dispatch", "goods18"],
        [ok_args, "legacy", "i7", "dispatch", "goods18"],
        [ok_args, "adjacent8", "i7", "dispatch", "goods18"],
        [ok_args, "invalid", "i7", "dispatch", "goods18"],
        [ok_args, "infra8", "i6", "dispatch", "goods18"],
        [ok_args, "infra8", "i8", "dispatch", "goods18"],
        [ok_args, "infra8", "i5", "dispatch", "goods18"],
        [ok_args, "infra8", "i2", "dispatch", "goods18"],
        [ok_args, "infra8", "i7", "arrival", "goods18"],
        [ok_args, "infra8", "i7", "dispatch", "goods8"],
        [ok_args, "infra8", "i7", "dispatch", "invalid"],
    ]
    for item in bad:
        assert(Config.road_level_mode(item[0], item[1], item[2], item[3], item[4]) == "invalid", str(item))

    # T1a: Independent cross-check from data/routes.csv and cities.csv (rank_candidate)
    var routes := _load_routes_csv()
    var ranks := _load_city_ranks()
    assert(routes.size() == 30)
    var levels := Config.road_levels(routes, Config.PATH_ROAD_LEVELS)
    assert(levels.size() == 30)
    var sha := Config.file_sha256(Config.PATH_ROAD_LEVELS)
    assert(sha.length() == 64)

    var changed := []
    var dist := {}
    var old_sum := 0
    var new_sum := 0
    for r in routes:
        var rid: String = r.route_id
        var ra: int = ranks[r.from]
        var rb: int = ranks[r.to]
        var expected_lv := int((ra + rb + 1) / 2)
        var lv: int = levels[rid]
        assert(lv == expected_lv and lv >= 1 and lv <= 10, rid)
        var old_add := 4 * (ra + rb)
        var new_add := 8 * lv
        var old_cap := maxi(160, 7 * old_add)
        var new_cap := maxi(160, 7 * new_add)
        old_sum += old_add
        new_sum += new_add
        dist[lv] = int(dist.get(lv, 0)) + 1
        if new_add != old_add:
            assert(new_add - old_add == 4 and new_cap - old_cap == 28, rid)
            changed.append(rid)
    assert(changed == CHANGED_10, str(changed))
    assert(dist == {3: 8, 4: 13, 5: 4, 6: 3, 7: 2}, str(dist))
    assert(old_sum == 984 and new_sum == 1024)

    # Row permutation invariance
    var entries := []
    for r in routes:
        entries.append([r.route_id, levels[r.route_id]])
    var rev_entries := entries.duplicate()
    rev_entries.reverse()
    var levels_rev := Config.road_levels(routes, _write_temp("reordered.csv", _csv_text(rev_entries)))
    assert(levels_rev == levels and levels_rev.keys() == levels.keys(), "CSV permutation must preserve mapping")

    # CSV defect rejections
    assert(Config.road_levels(routes, "user://does_not_exist_5f1.csv").is_empty())
    assert(Config.road_levels(routes, _write_temp("empty.csv", "")).is_empty())
    assert(Config.road_levels(routes, _write_temp("hdr_only.csv", "route_id,level\n")).is_empty())
    assert(Config.road_levels(routes, _write_temp("bad_hdr.csv", _csv_text(entries, "id,level"))).is_empty())
    assert(Config.road_levels(routes, _write_temp("swap_hdr.csv", _csv_text(entries, "level,route_id"))).is_empty())
    assert(Config.road_levels(routes, _write_temp("extra_hdr.csv", "route_id,level,note\nRT01,4,x\n")).is_empty())
    assert(Config.road_levels(routes, _write_temp("extra_col.csv", "route_id,level\nRT01,4,extra\n")).is_empty())
    assert(Config.road_levels(routes, _write_temp("short_col.csv", "route_id,level\nRT01\n")).is_empty())

    var unk_entries := entries.duplicate(true)
    unk_entries[29] = ["RT99", 4]
    assert(Config.road_levels(routes, _write_temp("unk_swap.csv", _csv_text(unk_entries))).is_empty())

    var dup_entries := entries.duplicate(true)
    dup_entries[29] = ["RT01", 4]
    assert(Config.road_levels(routes, _write_temp("dup_swap.csv", _csv_text(dup_entries))).is_empty())

    var dup_extra := entries.duplicate(true)
    dup_extra.append(["RT01", 4])
    assert(Config.road_levels(routes, _write_temp("dup_extra.csv", _csv_text(dup_extra))).is_empty())

    var miss_entries := entries.slice(0, 29)
    assert(Config.road_levels(routes, _write_temp("missing.csv", _csv_text(miss_entries))).is_empty())

    var blank_txt := "route_id,level\nRT01,4\n\nRT02,4\n"
    assert(Config.road_levels(routes, _write_temp("blank.csv", blank_txt)).is_empty())

    for bad_lv in ["", " ", "0", "11", "-1", "+4", "04", "4.0", "4.5", "abc", " 4", "4 "]:
        var bad_e := entries.duplicate(true)
        bad_e[0] = ["RT01", bad_lv]
        assert(Config.road_levels(routes, _write_temp("badlv_" + str(bad_lv.hash()) + ".csv", _csv_text(bad_e))).is_empty(), str(bad_lv))

    var blank_id := entries.duplicate(true)
    blank_id[0] = ["", 4]
    assert(Config.road_levels(routes, _write_temp("blank_id.csv", _csv_text(blank_id))).is_empty())


func _test_t1b_and_t1c_synthetic(products: Dictionary) -> void:
    var g18 := Config.goods(products, Config.PATH_18, Config.EXPECTED_18)
    assert(g18["PR073"] == 10 and g18["PR008"] == 5 and g18["PR083"] == 4)

    # T1b synthetic Lv 1, 2, 3, 10: added = 8, 16, 24, 80 and cap = 160, 160, 168, 560
    var lv_cases := [[1, 8, 160], [2, 16, 160], [3, 24, 168], [10, 80, 560]]
    for item in lv_cases:
        var lv: int = item[0]
        var exp_add: int = item[1]
        var exp_cap: int = item[2]
        var roads := {"RT91": {"a": "RE0001", "b": "RE0002", "days": 2, "rank2": 2 * lv}}
        assert(QueueRule.valid(roads, g18, 4, "i7"))
        var l := Plan.new_origin_ledger()
        for d in range(120, 145):
            l = Plan.charge_origin(l, roads, [], 4, d)
        # Same-day double charge guard
        var l_dup := Plan.charge_origin(l, roads, [], 4, 144)
        assert(Plan.settle_origin(l_dup, "RT91", "RE0001") == exp_cap)
        assert(Plan.settle_origin(l, "RT91", "RE0002") == exp_cap)
        # Consume size 10 (160 ticks) -> fits even at Lv.1
        assert(Plan.consume_origin(l, "RT91", "RE0001", 10 * 16))
        assert(Plan.settle_origin(l, "RT91", "RE0001") == exp_cap - 160)
        # Origin RE0002 remains independent at exp_cap
        assert(Plan.settle_origin(l, "RT91", "RE0002") == exp_cap)
        # Next day adds exp_add
        var l2 := Plan.charge_origin(l, roads, [], 4, 145)
        assert(Plan.settle_origin(l2, "RT91", "RE0001") == mini(exp_cap, exp_cap - 160 + exp_add))
        # Blockade freezes balance
        var l3 := Plan.charge_origin(l2, roads, ["RT91"], 4, 146)
        assert(Plan.settle_origin(l3, "RT91", "RE0001") == mini(exp_cap, exp_cap - 160 + exp_add))

    # T1c: 6/7/8 day preservation boundary check (QueueRule.WAIT == 7)
    var r_pres := {"RT92": {"a": "RE0002", "b": "RE0003", "days": 2, "rank2": 2}}
    for wait_days in [6, 7, 8]:
        var pl := Plan.charge_origin(Plan.new_origin_ledger(), r_pres, [], 4, 120)
        var j_wait := {
            "job_id": 500 + wait_days,
            "contract": 500 + wait_days,
            "src": "RE0001",
            "dest": "RE0003",
            "pid": "PR003",
            "size": 5,
            "index": 1,
            "elapsed": 2,
            "wait_since": 128 - wait_days,
            "state": "waiting",
            "eta": 130,
            "path": {"days": 4, "edges": ["RT91", "RT92"], "cities": ["RE0001", "RE0002", "RE0003"], "lengths": [2, 2]},
        }
        var inf := Infra.new()
        inf.origin_mode = true
        inf.unit_ticks = 16
        inf.preserve = true
        var ev := {"day": 128, "jobs": [], "edges": [], "resumed": [], "delayed": {}, "origin_ledger": pl, "origin_used": {}}
        var held := inf.resume_waiting({"1": j_wait}, ev)
        if wait_days < 7:
            assert(not held.has("RT92|RE0001"), "day-6 wait must not preserve")
        else:
            assert(held.has("RT92|RE0001"), "day>=7 wait must preserve")


func _run_child_t1b_f1() -> void:
    # Runs inside subprocess with: --mr5b2e1a5=infra8 --mr5b2e1a5d=i7 --mr5b2e1a5d3=dispatch --mr5b2e1a5e=goods18 --mr5b2e1a5f1=road10
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    assert(scene.startup_error.is_empty() and scene.market != null and scene.world != null)
    var m = scene.market
    var b = m.background
    var w: World = m.w
    assert(m.road_level_mode == "road10" and b.road_level_mode == "road10")
    assert(m.road_levels_csv_path == Config.PATH_ROAD_LEVELS)
    assert(m.road_levels_csv_sha256 == Config.file_sha256(Config.PATH_ROAD_LEVELS))
    assert(m.road_levels.size() == 30)
    # RT11: RE0010(3) + RE0012(4) => old rank2=7 (28t), F1 lv=4 => rank2=8 (32t, cap=224)
    assert(b.roads["RT11"].rank2 == 8 and b.roads["RT01"].rank2 == 8 and b.roads["RT23"].rank2 == 14)
    assert(w.cities["RE0001"].rank == 5 and w.cities["RE0002"].rank == 3 and w.cities["RE0010"].rank == 3)

    # Mutate single endpoint city rank -> F1 remains invariant on next-day process()!
    w.cities["RE0002"].rank = 9
    w.cities["RE0010"].rank = 9
    var res1: Dictionary = m.advance(true)
    assert(res1.ok)
    assert(b.roads["RT01"].rank2 == 8 and b.roads["RT11"].rank2 == 8)
    for okey in b.shipment.origin_ticks:
        if okey.begins_with("RT01|") or okey.begins_with("RT11|"):
            assert(b.shipment.origin_ticks[okey].added == 32, okey + ":" + str(b.shipment.origin_ticks[okey]))
    # Even if forced onto RE0001->RE0002 origin key via next day
    var res2: Dictionary = m.advance(true)
    assert(res2.ok)
    assert(b.roads["RT01"].rank2 == 8 and b.roads["RT11"].rank2 == 8)
    # Check F1 city-rank change invariance even on fresh configure()!
    var b2 := Infra.new()
    b2.goods_filter = b.goods_filter.duplicate()
    b2.road_level_mode = "road10"
    b2.road_levels = m.road_levels.duplicate()
    b2.road_levels["RT01"] = 8
    var saved_day := w.day
    w.day = 119
    assert(b2.configure(w, 1))
    w.day = saved_day
    # Only RT01 changed (lv=8 -> rank2=16), RT02/RT11 unchanged (lv=4 -> rank2=8)
    assert(b2.roads["RT01"].rank2 == 16 and b2.roads["RT02"].rank2 == 8 and b2.roads["RT11"].rank2 == 8)
    # Test Lv 1/2/3/10 in real Infra.configure with real QueueRule.valid
    for lv in [1, 2, 3, 10]:
        var b3 := Infra.new()
        b3.goods_filter = b.goods_filter.duplicate()
        b3.road_level_mode = "road10"
        b3.road_levels = m.road_levels.duplicate()
        b3.road_levels["RT01"] = lv
        w.day = 119
        assert(b3.configure(w, 1))
        w.day = saved_day
        assert(b3.roads["RT01"].rank2 == 2 * lv)

    # Also test invalid road_levels rejected at configure() when road_level_mode == "road10"
    var b_bad := Infra.new()
    b_bad.goods_filter = b.goods_filter.duplicate()
    b_bad.road_level_mode = "road10"
    b_bad.road_levels = m.road_levels.duplicate()
    b_bad.road_levels["RT01"] = 11
    w.day = 119
    assert(not b_bad.configure(w, 1))
    w.day = saved_day

    scene.free()
    print("5f1 CHILD_T1B_F1 PASS")


func _run_child_t1b_f0() -> void:
    # Runs inside subprocess WITHOUT --mr5b2e1a5f1 (F0 city_rank)
    var scene = load("res://scenes/mr4_sandbox.tscn").instantiate()
    scene.render = false
    scene.competition = "carrier_v1"
    root.add_child(scene)
    assert(scene.startup_error.is_empty() and scene.market != null and scene.world != null)
    var m = scene.market
    var b = m.background
    var w: World = m.w
    assert(m.road_level_mode == "city_rank" and b.road_level_mode == "city_rank")
    assert(m.road_levels.is_empty() and m.road_levels_csv_path.is_empty() and m.road_levels_csv_sha256.is_empty())
    assert(b.roads["RT01"].rank2 == 8 and b.roads["RT11"].rank2 == 7)
    # In F0, changing one endpoint city rank MUST change roads.rank2 on next advance()
    w.cities["RE0002"].rank = 9
    var res: Dictionary = m.advance(true)
    assert(res.ok and b.roads["RT01"].rank2 == 14)
    scene.free()
    print("5f1 CHILD_T1B_F0 PASS")


func _run_subtest(extra_args: Array) -> void:
    var args := [
        "--headless", "--path", ".", "--script",
        "res://others/tests/gom_c02c_mr5b2e1a5f1_road_level_unit.gd",
        "--",
        "--mr5b2a=relay_v1", "--mr5b2b=auto_v1", "--mr5b2c=guard_v1",
        "--mr5bb=background_v1", "--mr5bb-factor=0.025", "--mr5b2e1a2=reposition_v1",
        "--mr5b2e1a5=infra8", "--mr5b2e1a5d=i7", "--mr5b2e1a5d3=dispatch",
        "--mr5b2e1a5e=goods18",
    ]
    args.append_array(extra_args)
    var out := []
    var rc := OS.execute(OS.get_executable_path(), args, out, true)
    assert(rc == 0, "subtest failed: " + str(extra_args) + " -> " + "\n".join(out))
    var joined := "\n".join(out)
    assert(not "ERROR" in joined and not "SCRIPT ERROR" in joined and not "Assertion failed" in joined, joined)


func run() -> void:
    var args := OS.get_cmdline_user_args()
    if args.has("--child-t1b-f1"):
        _run_child_t1b_f1()
        quit()
        return
    if args.has("--child-t1b-f0"):
        _run_child_t1b_f0()
        quit()
        return

    var products := _load_products_from_csv()
    _test_t1a_flags_and_csv()
    _test_t1b_and_t1c_synthetic(products)
    _run_subtest(["--mr5b2e1a5f1=road10", "--child-t1b-f1"])
    _run_subtest(["--child-t1b-f0"])
    print("5f1 UNIT PASS (T1a 30-edge/permutation/rejects + T1b Lv1/2/3/10/rank-invariance/F0-coupled/1-edge-delta + T1c origin/unused/double-charge/overflow/blockade/size10/preserve-6-7-8)")
    quit()
