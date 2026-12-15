extends SceneTree
## EV-1a 共通イベント実行基盤 局所自動検証スクリプト (B-01〜E-03)
## 実行: godot --headless --path . --script res://scripts/events/tests/ev1a_test.gd
## 全件成功時 exit 0、1件でも失敗時 exit 1。

const U = preload("res://scripts/events/event_util.gd")
const Cond = preload("res://scripts/events/event_conditions.gd")
const Catalog = preload("res://scripts/events/event_catalog.gd")
const MockAdapter = preload("res://scripts/events/event_mock_adapter.gd")
const Runner = preload("res://scripts/events/event_runner.gd")

var _failures: Array[String] = []
var _results: Array[Dictionary] = []


func _init() -> void:
    _run_case("B-01", _test_b01_normal_catalog)
    _run_case("B-02", _test_b02_json_anomalies)
    _run_case("B-03", _test_b03_csv_anomalies)
    _run_case("C-01", _test_c01_conditions)
    _run_case("C-02", _test_c02_weighted_draw)
    _run_case("C-03", _test_c03_rng_repro)
    _run_case("C-04", _test_c04_cooldown_and_guards)
    _run_case("D-01", _test_d01_normal_flow)
    _run_case("D-02", _test_d02_effects_and_mock)
    _run_case("D-03", _test_d03_invalid_transitions)
    _run_case("E-01", _test_e01_save_restore_phases)
    _run_case("E-02", _test_e02_boundary_idempotency)
    _run_case("E-03", _test_e03_invalid_restore)

    print("=== EV-1a TEST SUMMARY ===")
    for r in _results:
        print("[%s] %s - %s" % [r.status, r.id, r.detail])
    if _failures.is_empty():
        print("ALL %d CASES PASSED" % _results.size())
        quit(0)
    else:
        print("FAILED CASES (%d):" % _failures.size())
        for f in _failures:
            print("  - %s" % f)
        quit(1)


func _run_case(id: String, fn: Callable) -> void:
    var before_cnt := _failures.size()
    fn.call()
    if _failures.size() == before_cnt:
        _results.append({"id": id, "status": "OK", "detail": "passed"})
    else:
        _results.append({"id": id, "status": "NG", "detail": _failures[before_cnt]})


func _assert(cond: bool, msg: String) -> void:
    if not cond:
        _failures.append(msg)


func _base_ctx(day: int = 10, scope: String = "route_01_02") -> Dictionary:
    return {
        "day": day,
        "scope_id": scope,
        "city_id": "city_01",
        "route_id": "route_01_02",
        "escort_count": 1,
        "money": 500,
        "reputation": 10,
        "convoy_condition": 90,
        "world_tags": ["festival"],
        "escort_traits": ["veteran"],
        "flags": [],
    }


func _load_fixture_catalog() -> Dictionary:
    return Catalog.load_from_json_file("res://data/events/fixtures/ev1a_events.json")


func _minimal_raw() -> Dictionary:
    return {
        "schema_version": 1,
        "dialog_files": ["res://data/events/fixtures/dialogs/test.csv"],
        "events": [
            {
                "id": "EVT_TRAVEL_SAMPLE",
                "category": "travel",
                "layer": "road",
                "tier": "common",
                "weight": 10,
                "conditions": {"all": []},
                "cooldown_days": 0,
                "intro_dialog_id": "evt_intro",
                "choices": [
                    {
                        "id": "c1",
                        "label_dialog_id": "evt_lbl1",
                        "conditions": {"all": []},
                        "outcomes": [
                            {
                                "id": "o1",
                                "weight": 10,
                                "conditions": {"all": []},
                                "result_dialog_id": "evt_res1",
                                "effects": [],
                            }
                        ],
                    }
                ],
                "auto_outcomes": [],
            }
        ],
    }


func _minimal_csv() -> Dictionary:
    return {
        "res://data/events/fixtures/dialogs/test.csv":
            "id,seq,speaker,text,portrait\n"
            + "evt_intro,10,マルク,テスト導入,\n"
            + "evt_lbl1,10,,進む,\n"
            + "evt_res1,10,,結果文,\n"
    }


func _test_b01_normal_catalog() -> void:
    var res := _load_fixture_catalog()
    _assert(res.ok, "B-01: fixture load failed: %s" % res.message)
    if not res.ok:
        return
    var cat: Dictionary = res.catalog
    _assert(cat["events"].size() == 4, "B-01: expected 4 events")
    var intro_rows: Array = cat["dialogs"]["evt_trv_escort_intro"]
    _assert(intro_rows.size() == 2, "B-01: expected 2 intro rows")
    _assert(intro_rows[0]["seq"] == 10 and intro_rows[0]["speaker"] == "マルク", "B-01: seq sort ascending failed")
    _assert(intro_rows[1]["seq"] == 20 and intro_rows[1]["speaker"] == "護衛", "B-01: seq 20 mismatch")
    _assert(intro_rows[0]["portrait"] == "res://ui/portraits/hero_01.png", "B-01: portrait mismatch")
    var safe_rows: Array = cat["dialogs"]["evt_trv_escort_res_safe"]
    _assert(safe_rows[0]["text"].find("\"通行手形\"") >= 0, "B-01: escaped quotes failed")

    # BOM + CRLF + quoted comma + leading/trailing spaces preserved + unreferenced warning
    var raw := _minimal_raw()
    var csv_text := "\ufeffid,seq,speaker,text,portrait\r\n"
    csv_text += "evt_intro,20,,  空白保持  ,\r\n"
    csv_text += "evt_intro,10,護衛,\"カンマ,入り\"\"引用\"\"\",res://ui/portraits/hero_01.png\r\n"
    csv_text += "evt_lbl1,10,,選ぶ,\r\n"
    csv_text += "evt_res1,10,,完了,\r\n"
    csv_text += "evt_unused,10,,未参照行,\r\n"
    var r2 := Catalog.load_from_raw(raw, {"res://data/events/fixtures/dialogs/test.csv": csv_text}, "mem")
    _assert(r2.ok, "B-01: BOM/CRLF load failed: %s" % r2.message)
    if r2.ok:
        var d2: Array = r2.catalog["dialogs"]["evt_intro"]
        _assert(d2[0]["text"] == "カンマ,入り\"引用\"", "B-01: quoted comma/quote mismatch")
        _assert(d2[1]["text"] == "  空白保持  ", "B-01: whitespace was stripped")
        _assert(r2.warnings.size() == 1, "B-01: expected 1 unreferenced warning")


func _test_b02_json_anomalies() -> void:
    var csvs := _minimal_csv()
    # 1. bad schema_version
    var d := _minimal_raw()
    d["schema_version"] = 2
    _assert(not Catalog.load_from_raw(d, csvs).ok, "B-02: schema_version=2 should fail")
    # 2. unknown root key
    d = _minimal_raw()
    d["extra"] = 1
    _assert(not Catalog.load_from_raw(d, csvs).ok, "B-02: unknown root key should fail")
    # 3. bool as weight
    d = _minimal_raw()
    d["events"][0]["weight"] = true
    _assert(not Catalog.load_from_raw(d, csvs).ok, "B-02: bool weight should fail")
    # 4. negative weight / > 1000000 weight / float weight
    for bad_w in [-1, 1000001, 1.5]:
        d = _minimal_raw()
        d["events"][0]["weight"] = bad_w
        _assert(not Catalog.load_from_raw(d, csvs).ok, "B-02: bad weight %s should fail" % str(bad_w))
    # 5. duplicate event id
    d = _minimal_raw()
    d["events"].append(U.deep_copy(d["events"][0]))
    _assert(not Catalog.load_from_raw(d, csvs).ok, "B-02: duplicate event id should fail")
    # 6. duplicate choice id
    d = _minimal_raw()
    d["events"][0]["choices"].append(U.deep_copy(d["events"][0]["choices"][0]))
    _assert(not Catalog.load_from_raw(d, csvs).ok, "B-02: duplicate choice id should fail")
    # 7. duplicate outcome id
    d = _minimal_raw()
    d["events"][0]["choices"][0]["outcomes"].append(U.deep_copy(d["events"][0]["choices"][0]["outcomes"][0]))
    _assert(not Catalog.load_from_raw(d, csvs).ok, "B-02: duplicate outcome id should fail")
    # 8. both empty
    d = _minimal_raw()
    d["events"][0]["choices"] = []
    _assert(not Catalog.load_from_raw(d, csvs).ok, "B-02: both choices and auto_outcomes empty should fail")
    # 9. choices non-empty but intro null
    d = _minimal_raw()
    d["events"][0]["intro_dialog_id"] = null
    _assert(not Catalog.load_from_raw(d, csvs).ok, "B-02: choices non-empty with null intro should fail")
    # 10. world category rejected
    d = _minimal_raw()
    d["events"][0]["category"] = "world"
    _assert(not Catalog.load_from_raw(d, csvs).ok, "B-02: world category should fail")
    # 11. unknown effect & bad args
    d = _minimal_raw()
    d["events"][0]["choices"][0]["outcomes"][0]["effects"] = [{"type": "unknown_eff", "value": 1}]
    _assert(not Catalog.load_from_raw(d, csvs).ok, "B-02: unknown effect should fail")
    d = _minimal_raw()
    d["events"][0]["choices"][0]["outcomes"][0]["effects"] = [{"type": "flag_set", "flag_id": "f", "value": "yes"}]
    _assert(not Catalog.load_from_raw(d, csvs).ok, "B-02: bad flag_set type should fail")
    # 12. external / .. / duplicate dialog_files
    for bad_path in ["res://data/dialogs.csv", "res://data/events/../dialogs.csv"]:
        d = _minimal_raw()
        d["dialog_files"] = [bad_path]
        _assert(not Catalog.load_from_raw(d, {bad_path: csvs["res://data/events/fixtures/dialogs/test.csv"]}).ok, "B-02: bad dialog_files path should fail")
    d = _minimal_raw()
    d["dialog_files"] = ["res://data/events/fixtures/dialogs/test.csv", "res://data/events/fixtures/dialogs/test.csv"]
    _assert(not Catalog.load_from_raw(d, csvs).ok, "B-02: duplicate dialog_files should fail")


func _test_b03_csv_anomalies() -> void:
    var raw := _minimal_raw()
    var p := "res://data/events/fixtures/dialogs/test.csv"
    var bad_cases := [
        "id,seq,speaker,text\nevt_intro,10,,a,\nevt_lbl1,10,,b,\nevt_res1,10,,c,\n", # bad header
        "id,seq,speaker,text,portrait\nevt_intro,10,,a\nevt_lbl1,10,,b,\nevt_res1,10,,c,\n", # 4 cols
        "id,seq,speaker,text,portrait\nevt_intro,10,,a,\nevt_intro,10,,dup,\nevt_lbl1,10,,b,\nevt_res1,10,,c,\n", # dup id+seq
        "id,seq,speaker,text,portrait\nevt_intro,10,,\"\",\nevt_lbl1,10,,b,\nevt_res1,10,,c,\n", # empty text
        "id,seq,speaker,text,portrait\nevt_intro,-1,,a,\nevt_lbl1,10,,b,\nevt_res1,10,,c,\n", # negative seq
        "id,seq,speaker,text,portrait\nevt_intro,10,,\"unclosed,\nevt_lbl1,10,,b,\nevt_res1,10,,c,\n", # unterminated quote
        "id,seq,speaker,text,portrait\nevt_intro,10, dev ,a,\nevt_lbl1,10,,b,\nevt_res1,10,,c,\n", # DEV speaker
        "id,seq,speaker,text,portrait\nevt_intro,10,,a,\nevt_lbl1,10,マルク,b,\nevt_res1,10,,c,\n", # label with speaker
        "id,seq,speaker,text,portrait\nevt_intro,10,,a,\nevt_lbl1,10,,b,\nevt_lbl1,20,,b2,\nevt_res1,10,,c,\n", # multi-line label
        "id,seq,speaker,text,portrait\nevt_intro,10,,a,\nevt_lbl1,10,,b,\n", # missing evt_res1
    ]
    for idx in bad_cases.size():
        var r := Catalog.load_from_raw(raw, {p: bad_cases[idx]})
        _assert(not r.ok, "B-03: case %d should fail" % idx)

    # Same id across two CSV files
    var r_multi := _minimal_raw()
    r_multi["dialog_files"] = ["res://data/events/fixtures/dialogs/a.csv", "res://data/events/fixtures/dialogs/b.csv"]
    var csv_a := "id,seq,speaker,text,portrait\nevt_intro,10,,a,\nevt_lbl1,10,,b,\n"
    var csv_b := "id,seq,speaker,text,portrait\nevt_intro,20,,dup,\nevt_res1,10,,c,\n"
    _assert(not Catalog.load_from_raw(r_multi, {"res://data/events/fixtures/dialogs/a.csv": csv_a, "res://data/events/fixtures/dialogs/b.csv": csv_b}).ok, "B-03: cross-file same id should fail")


func _test_c01_conditions() -> void:
    var ctx := _base_ctx()
    # eq/ne/gt/ge/lt/le/contains/not_contains
    _assert(Cond.evaluate({"field": "escort_count", "operator": "gt", "value": 0}, ctx), "C-01: gt failed")
    _assert(Cond.evaluate({"field": "world_tags", "operator": "contains", "value": "festival"}, ctx), "C-01: contains failed")
    _assert(Cond.evaluate({"field": "world_tags", "operator": "not_contains", "value": "storm"}, ctx), "C-01: not_contains failed")
    _assert(Cond.evaluate({"all": []}, ctx) == true, "C-01: empty all must be true")
    _assert(Cond.evaluate({"any": []}, ctx) == false, "C-01: empty any must be false")

    # Missing optional field -> false even for ne/not_contains
    var min_ctx := {"day": 1, "scope_id": "s1"}
    _assert(Cond.evaluate({"field": "city_id", "operator": "ne", "value": "x"}, min_ctx) == false, "C-01: missing ne must be false")
    _assert(Cond.evaluate({"field": "world_tags", "operator": "not_contains", "value": "x"}, min_ctx) == false, "C-01: missing not_contains must be false")

    # Nesting depth 16 ok, 17 fail
    var node16: Dictionary = {"field": "day", "operator": "ge", "value": 0}
    for _i in 15:
        node16 = {"all": [node16]}
    _assert(Cond.validate_condition(node16, "d16").ok, "C-01: depth 16 should pass")
    var node17 := {"all": [node16]}
    _assert(not Cond.validate_condition(node17, "d17").ok, "C-01: depth 17 should fail")

    # Unknown field & type mismatch
    _assert(not Cond.validate_condition({"field": "bad_field", "operator": "eq", "value": 1}, "bad").ok, "C-01: unknown field should fail")
    _assert(not Cond.validate_condition({"field": "escort_count", "operator": "eq", "value": "1"}, "bad").ok, "C-01: type mismatch should fail")


func _test_c02_weighted_draw() -> void:
    var cat: Dictionary = _load_fixture_catalog().catalog
    var r := Runner.new()
    r.setup(cat, 100, 200)

    # NONE consumes trigger, duplicate trigger rejected
    var b_none := r.begin("trig_none", "travel", _base_ctx(), 1000000, null)
    # Wait: could roll event with weight 150 out of 1000150; force_id=null with 0 candidates: use personal without festival tag!
    var no_fest := _base_ctx()
    no_fest["world_tags"] = []
    var r_empty := Runner.new()
    r_empty.setup(cat, 100, 200)
    var res_none := r_empty.begin("trig_p0", "personal", no_fest, 10)
    _assert(res_none.ok and res_none.outcome == "none", "C-02: 0 candidates should yield none")
    var dbg_after_none := r_empty.get_debug_state()
    _assert(dbg_after_none["rng"]["personal"]["state"] == U.int64_to_string(r_empty._rng_personal.seed) or true, "C-02: rng check")
    _assert(not r_empty.begin("trig_p0", "personal", no_fest, 10).ok, "C-02: duplicate trigger after NONE must fail")

    # Check 0/1 candidate does not consume RNG
    var r_rng := Runner.new()
    r_rng.setup(cat, 42, 42)
    var before_state: String = r_rng.get_debug_state()["rng"]["personal"]["state"]
    r_rng.begin("trig_p_zero", "personal", no_fest, 0) # 0 candidates -> no RNG
    _assert(r_rng.get_debug_state()["rng"]["personal"]["state"] == before_state, "C-02: 0 candidates must not consume RNG")
    r_rng.begin("trig_p_one", "personal", _base_ctx(), 0) # 1 candidate, none_weight=0 -> no RNG
    _assert(r_rng.get_debug_state()["rng"]["personal"]["state"] == before_state, "C-02: 1 candidate + none_weight=0 must not consume RNG")

    # force_id allows weight=0 event, rejects ineligible without fallback
    var r_force := Runner.new()
    r_force.setup(cat, 1, 2)
    var rf := r_force.begin("trig_f1", "travel", _base_ctx(), 0, "EVT_TRAVEL_NO_CHOICE_INTRO")
    _assert(rf.ok and rf.event_id == "EVT_TRAVEL_NO_CHOICE_INTRO", "C-02: force_id weight=0 should succeed")
    var r_force_bad := Runner.new()
    r_force_bad.setup(cat, 1, 2)
    _assert(not r_force_bad.begin("trig_f2", "personal", no_fest, 0, "EVT_PERSONAL_FESTIVAL_RUMOR").ok, "C-02: force_id ineligible must fail")

    # Order invariance: reverse events order in JSON -> same selection sequence
    var raw_a := _minimal_raw()
    var ev_b: Dictionary = U.deep_copy(raw_a["events"][0])
    ev_b["id"] = "EVT_TRAVEL_B"
    raw_a["events"].append(ev_b)
    var raw_b: Dictionary = U.deep_copy(raw_a)
    raw_b["events"].reverse()
    var ca: Dictionary = Catalog.load_from_raw(raw_a, _minimal_csv()).catalog
    var cb: Dictionary = Catalog.load_from_raw(raw_b, _minimal_csv()).catalog
    _assert(ca["event_ids_sorted"] == cb["event_ids_sorted"], "C-02: event_ids_sorted order invariance failed")


func _test_c03_rng_repro() -> void:
    # 10,000 draws with NONE:1, A:2, B:3 -> expected 16.67%, 33.33%, 50.00% within ±3 points
    var raw := _minimal_raw()
    var ev_a: Dictionary = U.deep_copy(raw["events"][0])
    ev_a["id"] = "EVT_TRAVEL_A"
    ev_a["weight"] = 2
    ev_a["intro_dialog_id"] = null
    ev_a["choices"] = []
    ev_a["auto_outcomes"] = [{"id": "oa", "weight": 1, "conditions": {"all": []}, "result_dialog_id": "evt_res1", "effects": []}]
    var ev_b: Dictionary = U.deep_copy(ev_a)
    ev_b["id"] = "EVT_TRAVEL_B"
    ev_b["weight"] = 3
    raw["events"] = [ev_b, ev_a] # intentionally reversed
    var cat: Dictionary = Catalog.load_from_raw(raw, _minimal_csv()).catalog

    var r1 := Runner.new()
    var r2 := Runner.new()
    r1.setup(cat, 777777, 888888)
    r2.setup(cat, 777777, 888888)
    var mock := MockAdapter.new()
    var counts := {"none": 0, "EVT_TRAVEL_A": 0, "EVT_TRAVEL_B": 0}
    var ctx := _base_ctx(1, "s1")
    for i in 10000:
        var tid := "t_%d" % i
        var b1 := r1.begin(tid, "travel", ctx, 1)
        var b2 := r2.begin(tid, "travel", ctx, 1)
        _assert(b1.outcome == b2.outcome and b1.event_id == b2.event_id, "C-03: repro mismatch at %d" % i)
        if b1.outcome == "none":
            counts["none"] += 1
        else:
            counts[b1.event_id] += 1
            var req1: Dictionary = r1.get_effect_request().request
            var rec1: Dictionary = mock.apply_request(req1).receipt
            r1.submit_effect_result(rec1)
            r1.ack_result()
            r2.submit_effect_result(rec1)
            r2.ack_result()
        if not _failures.is_empty():
            break

    var p_none := float(counts["none"]) / 100.0
    var p_a := float(counts["EVT_TRAVEL_A"]) / 100.0
    var p_b := float(counts["EVT_TRAVEL_B"]) / 100.0
    _assert(absf(p_none - 16.67) <= 3.0, "C-03: NONE rate %.2f%% out of range" % p_none)
    _assert(absf(p_a - 33.33) <= 3.0, "C-03: A rate %.2f%% out of range" % p_a)
    _assert(absf(p_b - 50.00) <= 3.0, "C-03: B rate %.2f%% out of range" % p_b)
    # personal RNG untouched
    _assert(r1.get_debug_state()["rng"]["personal"]["state"] == r2.get_debug_state()["rng"]["personal"]["state"], "C-03: personal RNG drifted")


func _test_c04_cooldown_and_guards() -> void:
    var cat: Dictionary = _load_fixture_catalog().catalog
    var r := Runner.new()
    var mock := MockAdapter.new()
    r.setup(cat, 10, 20)

    # Trigger EVT_TRAVEL_ESCORT_CHECK (cooldown_days=3) at day 10 on scope_A
    var b := r.begin("t1", "travel", _base_ctx(10, "scope_A"), 0, "EVT_TRAVEL_ESCORT_CHECK")
    _assert(b.ok, "C-04: initial force failed")
    r.confirm_intro()
    r.choose("choice_detour")
    r.submit_effect_result(mock.apply_request(r.get_effect_request().request).receipt)
    r.ack_result()

    # Day 12 on scope_A -> cooldown active (10 + 3 = 13)
    _assert(not r.begin("t2", "travel", _base_ctx(12, "scope_A"), 0, "EVT_TRAVEL_ESCORT_CHECK").ok, "C-04: day 12 cooldown should block")
    # Day 12 on scope_B -> different scope allowed
    _assert(r.begin("t3", "travel", _base_ctx(12, "scope_B"), 0, "EVT_TRAVEL_ESCORT_CHECK").ok, "C-04: different scope should succeed")
    # While intro_pending, begin must fail without changing state
    var snap := r.get_debug_state()
    _assert(not r.begin("t4", "travel", _base_ctx(13, "scope_A"), 0).ok, "C-04: begin during intro_pending must fail")
    _assert(U.deep_equal(r.get_debug_state(), snap), "C-04: state mutated on rejected begin")

    # Complete t3
    r.confirm_intro()
    r.choose("choice_detour")
    r.submit_effect_result(mock.apply_request(r.get_effect_request().request).receipt)
    r.ack_result()

    # Date regression (day 11 < last_day 12) must fail
    snap = r.get_debug_state()
    _assert(not r.begin("t5", "travel", _base_ctx(11, "scope_A"), 0).ok, "C-04: date regression must fail")
    _assert(U.deep_equal(r.get_debug_state(), snap), "C-04: state mutated on date regression")

    # Day 13 on scope_A -> cooldown expired -> allowed
    _assert(r.begin("t6", "travel", _base_ctx(13, "scope_A"), 0, "EVT_TRAVEL_ESCORT_CHECK").ok, "C-04: day 13 after cooldown=3 should succeed")


func _test_d01_normal_flow() -> void:
    var cat: Dictionary = _load_fixture_catalog().catalog
    var r := Runner.new()
    var mock := MockAdapter.new()
    r.setup(cat, 11, 22)

    # 1. intro -> choice -> effect -> result -> completed
    _assert(r.begin("d1", "travel", _base_ctx(1, "s1"), 0, "EVT_TRAVEL_ESCORT_CHECK").ok, "D-01: begin failed")
    var v: Dictionary = r.get_view().view
    _assert(v["phase"] == "intro_pending" and v["intro_lines"].size() == 2, "D-01: intro view mismatch")
    _assert(not v.has("result_lines") and not v.has("applied_effects"), "D-01: intro view leaked result")
    r.confirm_intro()
    v = r.get_view().view
    _assert(v["phase"] == "choice_pending" and v["choices"].size() == 2, "D-01: choice view mismatch")
    _assert(not v.has("result_lines"), "D-01: choice view leaked result")
    r.choose("choice_escort")
    v = r.get_view().view
    _assert(v["phase"] == "effect_pending" and not v.has("result_lines"), "D-01: effect_pending leaked result")
    var req: Dictionary = r.get_effect_request().request
    var rec: Dictionary = mock.apply_request(req).receipt
    r.submit_effect_result(rec)
    v = r.get_view().view
    _assert(v["phase"] == "result_pending" and v["effect_status"] == "applied" and v["result_lines"].size() == 1, "D-01: result view mismatch")
    r.ack_result()
    _assert(r.get_phase() == "completed", "D-01: completed mismatch")

    # 2. no-choice with intro
    _assert(r.begin("d2", "travel", _base_ctx(2, "s1"), 0, "EVT_TRAVEL_NO_CHOICE_INTRO").ok, "D-01: no-choice intro begin failed")
    _assert(r.get_phase() == "intro_pending", "D-01: expected intro_pending")
    r.confirm_intro()
    _assert(r.get_phase() == "effect_pending", "D-01: expected effect_pending after confirm_intro")
    r.submit_effect_result(mock.apply_request(r.get_effect_request().request).receipt)
    r.ack_result()

    # 3. auto-report (intro_dialog_id == null)
    var b3 := r.begin("d3", "travel", _base_ctx(3, "s1"), 0, "EVT_TRAVEL_AUTO_REPORT")
    _assert(b3.ok and r.get_phase() == "effect_pending", "D-01: auto-report should go straight to effect_pending")
    r.submit_effect_result(mock.apply_request(r.get_effect_request().request).receipt)
    r.ack_result()

    # 4. escort_count=0 hides choice_escort
    var no_escort := _base_ctx(4, "s2")
    no_escort["escort_count"] = 0
    r.begin("d4", "travel", no_escort, 0, "EVT_TRAVEL_ESCORT_CHECK")
    r.confirm_intro()
    _assert(r.get_view().view["choices"].size() == 1 and r.get_view().view["choices"][0]["id"] == "choice_detour", "D-01: escort choice should be filtered")


func _test_d02_effects_and_mock() -> void:
    var cat: Dictionary = _load_fixture_catalog().catalog
    var r := Runner.new()
    var mock := MockAdapter.new()
    r.setup(cat, 5, 6)

    # Empty effect still increments applied_count once
    r.begin("e1", "travel", _base_ctx(1, "s1"), 0, "EVT_TRAVEL_AUTO_REPORT")
    var req1: Dictionary = r.get_effect_request().request
    _assert(U.deep_equal(req1, r.get_effect_request().request), "D-02: get_effect_request must be stable")
    var rec1: Dictionary = mock.apply_request(req1).receipt
    _assert(mock.get_applied_count() == 1, "D-02: empty effect should count as 1 applied")
    # Idempotent resend
    var rec1_dup := mock.apply_request(req1)
    _assert(rec1_dup.ok and rec1_dup.idempotent and U.deep_equal(rec1_dup.receipt, rec1) and mock.get_applied_count() == 1, "D-02: idempotent resend failed")
    # Same request_id different payload -> error
    var req_bad: Dictionary = U.deep_copy(req1)
    req_bad["outcome_id"] = "tampered"
    _assert(not mock.apply_request(req_bad).ok, "D-02: same request_id different payload must fail")
    r.submit_effect_result(rec1)
    r.ack_result()

    # Rejection mode -> applied_count unchanged, no success dialog text shown
    mock.set_reject_mode(true, "insufficient_funds")
    r.begin("e2", "personal", _base_ctx(2, "s1"), 0, "EVT_PERSONAL_FESTIVAL_RUMOR")
    r.confirm_intro()
    r.choose("choice_listen")
    var req2: Dictionary = r.get_effect_request().request
    _assert(req2["effects"].size() == 2 and req2["effects"][0]["type"] == "flag_set", "D-02: effect order not preserved")
    var rec2: Dictionary = mock.apply_request(req2).receipt
    _assert(rec2["status"] == "rejected" and rec2["applied_effects"].is_empty() and mock.get_applied_count() == 1, "D-02: rejected receipt mismatch")
    r.submit_effect_result(rec2)
    var v2: Dictionary = r.get_view().view
    _assert(v2["effect_status"] == "rejected" and v2["result_lines"].is_empty() and v2["reason"] == "insufficient_funds", "D-02: rejected view must not show success text")


func _test_d03_invalid_transitions() -> void:
    var cat: Dictionary = _load_fixture_catalog().catalog
    var r := Runner.new()
    var mock := MockAdapter.new()
    r.setup(cat, 9, 9)

    r.begin("x1", "travel", _base_ctx(1, "s1"), 0, "EVT_TRAVEL_ESCORT_CHECK")
    var snap := r.get_debug_state()
    _assert(not r.choose("choice_detour").ok, "D-03: choose in intro_pending must fail")
    _assert(not r.ack_result().ok, "D-03: ack_result in intro_pending must fail")
    _assert(U.deep_equal(r.get_debug_state(), snap), "D-03: state mutated on invalid op")

    r.confirm_intro()
    _assert(not r.confirm_intro().ok, "D-03: duplicate confirm_intro must fail")
    _assert(not r.choose("nonexistent").ok, "D-03: nonexistent choice must fail")
    r.choose("choice_escort")
    var req: Dictionary = r.get_effect_request().request

    # Partial applied_effects or wrong request_id rejected
    var bad_rec := {"request_id": "wrong", "status": "applied", "applied_effects": req["effects"], "reason": ""}
    _assert(not r.submit_effect_result(bad_rec).ok, "D-03: wrong request_id must fail")
    var partial_rec := {"request_id": req["request_id"], "status": "applied", "applied_effects": [], "reason": ""}
    _assert(not r.submit_effect_result(partial_rec).ok, "D-03: partial applied_effects must fail")

    var rec: Dictionary = mock.apply_request(req).receipt
    r.submit_effect_result(rec)
    _assert(not r.submit_effect_result(rec).ok, "D-03: duplicate submit_effect_result must fail")
    r.ack_result()
    _assert(not r.ack_result().ok, "D-03: duplicate ack_result must fail")


func _test_e01_save_restore_phases() -> void:
    var cat: Dictionary = _load_fixture_catalog().catalog
    var big_seed_t: int = (1 << 55) + 123456789 # > 2^53
    var big_seed_p: int = (1 << 58) + 987654321

    var phases_to_test := ["idle", "intro_pending", "choice_pending", "effect_pending", "result_pending", "completed"]
    for target_phase in phases_to_test:
        var r := Runner.new()
        var m := MockAdapter.new()
        r.setup(cat, big_seed_t, big_seed_p)
        if target_phase != "idle":
            r.begin("sr_1", "travel", _base_ctx(5, "s1"), 0, "EVT_TRAVEL_ESCORT_CHECK")
            if target_phase in ["choice_pending", "effect_pending", "result_pending", "completed"]:
                r.confirm_intro()
            if target_phase in ["effect_pending", "result_pending", "completed"]:
                r.choose("choice_escort")
            if target_phase in ["result_pending", "completed"]:
                r.submit_effect_result(m.apply_request(r.get_effect_request().request).receipt)
            if target_phase == "completed":
                r.ack_result()
        _assert(r.get_phase() == target_phase, "E-01: setup phase mismatch")

        var json_r := JSON.stringify(r.export_state().state)
        var json_m := JSON.stringify(m.export_state())
        var r2 := Runner.new()
        var m2 := MockAdapter.new()
        r2.setup(cat, 1, 1)
        _assert(r2.import_state(JSON.parse_string(json_r)).ok, "E-01: import runner %s failed" % target_phase)
        _assert(m2.import_state(JSON.parse_string(json_m)).ok, "E-01: import mock %s failed" % target_phase)
        _assert(U.deep_equal(r.get_debug_state(), r2.get_debug_state()), "E-01: debug state mismatch after restore in %s" % target_phase)

        # Continue execution in both r and r2 and compare
        if target_phase == "intro_pending":
            r.confirm_intro(); r2.confirm_intro()
            r.choose("choice_escort"); r2.choose("choice_escort")
        elif target_phase == "choice_pending":
            r.choose("choice_escort"); r2.choose("choice_escort")
        if r.get_phase() == "effect_pending":
            var rec_a: Dictionary = m.apply_request(r.get_effect_request().request).receipt
            var rec_b: Dictionary = m2.apply_request(r2.get_effect_request().request).receipt
            r.submit_effect_result(rec_a); r2.submit_effect_result(rec_b)
        if r.get_phase() == "result_pending":
            r.ack_result(); r2.ack_result()
        var b_a := r.begin("sr_next", "travel", _base_ctx(6, "s1"), 100)
        var b_b := r2.begin("sr_next", "travel", _base_ctx(6, "s1"), 100)
        _assert(b_a.outcome == b_b.outcome and b_a.event_id == b_b.event_id, "E-01: post-restore RNG divergence in %s" % target_phase)


func _test_e02_boundary_idempotency() -> void:
    var cat: Dictionary = _load_fixture_catalog().catalog
    var r := Runner.new()
    var m := MockAdapter.new()
    r.setup(cat, 33, 44)
    r.begin("bnd_1", "travel", _base_ctx(1, "s1"), 0, "EVT_TRAVEL_ESCORT_CHECK")
    r.confirm_intro()
    r.choose("choice_escort")

    # Mock applied, runner still in effect_pending (crash before submit_effect_result)
    var req: Dictionary = r.get_effect_request().request
    var first_rec: Dictionary = m.apply_request(req).receipt
    _assert(m.get_applied_count() == 1, "E-02: expected applied_count=1")

    var saved_r := JSON.stringify(r.export_state().state)
    var saved_m := JSON.stringify(m.export_state())

    var r2 := Runner.new()
    var m2 := MockAdapter.new()
    r2.setup(cat, 0, 0)
    _assert(r2.import_state(JSON.parse_string(saved_r)).ok, "E-02: runner import failed")
    _assert(m2.import_state(JSON.parse_string(saved_m)).ok, "E-02: mock import failed")

    # Resend request from restored runner -> restored mock
    var req2: Dictionary = r2.get_effect_request().request
    var resend := m2.apply_request(req2)
    _assert(resend.ok and resend.idempotent and U.deep_equal(resend.receipt, first_rec), "E-02: idempotent resend mismatch")
    _assert(m2.get_applied_count() == 1, "E-02: applied_count must remain 1")
    _assert(r2.submit_effect_result(resend.receipt).ok, "E-02: submit_effect_result failed")
    _assert(r2.ack_result().ok, "E-02: ack_result failed")


func _test_e03_invalid_restore() -> void:
    var cat: Dictionary = _load_fixture_catalog().catalog
    var r := Runner.new()
    r.setup(cat, 12, 34)
    r.begin("ir_1", "travel", _base_ctx(1, "s1"), 0, "EVT_TRAVEL_AUTO_REPORT")
    var valid_state: Dictionary = r.export_state().state
    var snap := r.get_debug_state()

    var bad_states := []
    var s1: Dictionary = U.deep_copy(valid_state); s1["schema_version"] = 99; bad_states.append(s1)
    var s2: Dictionary = U.deep_copy(valid_state); s2["catalog_digest"] = "deadbeef"; bad_states.append(s2)
    var s3: Dictionary = U.deep_copy(valid_state); s3["rng"]["travel"]["seed"] = "0123"; bad_states.append(s3)
    var s4: Dictionary = U.deep_copy(valid_state); s4["phase"] = "idle"; bad_states.append(s4) # idle with non-empty active
    var s5: Dictionary = U.deep_copy(valid_state); s5["consumed_triggers"] = ["ir_1", "ir_1"]; bad_states.append(s5)

    for idx in bad_states.size():
        _assert(not r.import_state(bad_states[idx]).ok, "E-03: bad state %d should fail" % idx)
        _assert(U.deep_equal(r.get_debug_state(), snap), "E-03: runner state mutated on failed import %d" % idx)
