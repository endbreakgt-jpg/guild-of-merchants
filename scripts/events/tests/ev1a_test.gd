extends SceneTree
## EV-1a 共通イベント実行基盤 局所自動検証スクリプト (B-01〜E-03)
## 実行: godot --headless --path . --script res://scripts/events/tests/ev1a_test.gd
## 全件成功時 exit 0、1件でも失敗時 exit 1。

const U = preload("res://scripts/events/event_util.gd")
const Cond = preload("res://scripts/events/event_conditions.gd")
const Catalog = preload("res://scripts/events/event_catalog.gd")
const MockAdapter = preload("res://scripts/events/event_mock_adapter.gd")
const Runner = preload("res://scripts/events/event_runner.gd")

const EXPECTED_CASE_IDS := [
    "B-01", "B-02", "B-03",
    "C-01", "C-02", "C-03", "C-04",
    "D-01", "D-02", "D-03",
    "E-01", "E-02", "E-03",
    "R-01", "R-02", "R-03", "R-04", "R-05",
]

var _failures: Array[String] = []
var _results: Array[Dictionary] = []
var _case_completed: bool = false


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
    _run_case("R-01", _test_r01_catalog_isolation)
    _run_case("R-02", _test_r02_import_state_consistency)
    _run_case("R-03", _test_r03_mock_ledger_and_effect_validation)
    _run_case("R-04", _test_r04_outcome_weight_overflow)
    _run_case("R-05", _test_r05_rng_repro_and_rejected_restore)

    # 全期待ケースが揃って完了したか照合
    var seen_ok := 0
    for expected_id in EXPECTED_CASE_IDS:
        var found := false
        for r in _results:
            if r.id == expected_id:
                found = true
                if r.status == "OK":
                    seen_ok += 1
                break
        if not found:
            _failures.append("missing expected test case: %s" % expected_id)

    print("=== EV-1a TEST SUMMARY ===")
    for r in _results:
        print("[%s] %s - %s" % [r.status, r.id, r.detail])
    if _failures.is_empty() and _results.size() == EXPECTED_CASE_IDS.size() and seen_ok == EXPECTED_CASE_IDS.size():
        print("ALL %d/%d CASES PASSED" % [seen_ok, EXPECTED_CASE_IDS.size()])
        quit(0)
    else:
        print("FAILED CASES (%d):" % _failures.size())
        for f in _failures:
            print("  - %s" % f)
        quit(1)


func _run_case(id: String, fn: Callable) -> void:
    var outcome := _execute_case_callable(id, fn)
    _results.append({"id": id, "status": outcome.status, "detail": outcome.detail})


func _execute_case_callable(id: String, fn: Callable, record_failures: bool = true) -> Dictionary:
    var before_cnt := _failures.size()
    _case_completed = false
    fn.call()
    if not _case_completed:
        var abort_msg := "%s: test aborted before completion" % id
        if record_failures:
            _failures.append(abort_msg)
        return {"status": "NG", "detail": abort_msg}
    if _failures.size() == before_cnt:
        return {"status": "OK", "detail": "passed"}
    return {"status": "NG", "detail": _failures[before_cnt]}


func _mark_done() -> void:
    _case_completed = true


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
    _mark_done()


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
    _mark_done()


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
    _mark_done()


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
    _mark_done()


func _test_c02_weighted_draw() -> void:
    var cat: Dictionary = _load_fixture_catalog().catalog
    # NONE consumes trigger, duplicate trigger rejected, 0 candidates -> no RNG consumed
    var no_fest := _base_ctx()
    no_fest["world_tags"] = []
    var r_empty := Runner.new()
    r_empty.setup(cat, 100, 200)
    var before_empty_state: String = r_empty.get_debug_state()["rng"]["personal"]["state"]
    var res_none := r_empty.begin("trig_p0", "personal", no_fest, 10)
    _assert(res_none.ok and res_none.outcome == "none", "C-02: 0 candidates should yield none")
    var dbg_after_none := r_empty.get_debug_state()
    _assert(dbg_after_none["rng"]["personal"]["state"] == before_empty_state, "C-02: 0 candidates must not consume RNG")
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
    _mark_done()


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
    _mark_done()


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
    _mark_done()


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
    _mark_done()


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
    _mark_done()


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
    _mark_done()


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
    _mark_done()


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
    _mark_done()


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
    _mark_done()


func _test_r01_catalog_isolation() -> void:
    var cat: Dictionary = _load_fixture_catalog().catalog
    var r := Runner.new()
    r.setup(cat, 101, 202)

    # Mutate caller's catalog aggressively after setup()
    cat["events"]["EVT_TRAVEL_ESCORT_CHECK"]["choices"][0]["outcomes"][0]["effects"].append({"type": "money_delta", "value": 9999})
    cat["events"]["EVT_TRAVEL_ESCORT_CHECK"]["choices"].clear()
    cat["dialogs"]["evt_trv_escort_intro"][0]["text"] = "TAMPERED"
    cat["event_ids_sorted"].clear()
    cat["events"].clear()

    var b := r.begin("r01_1", "travel", _base_ctx(1, "s1"), 0, "EVT_TRAVEL_ESCORT_CHECK")
    _assert(b.ok and b.event_id == "EVT_TRAVEL_ESCORT_CHECK", "R-01: runner affected by caller catalog clear")
    var v: Dictionary = r.get_view().view
    _assert(v["intro_lines"][0]["text"] != "TAMPERED", "R-01: runner dialog mutated by caller")
    _assert(r.confirm_intro().ok, "R-01: confirm_intro failed after caller cleared choices")
    var vc: Dictionary = r.get_view().view
    _assert(vc["choices"].size() == 2, "R-01: runner choices affected by caller mutation")
    _assert(r.choose("choice_escort").ok, "R-01: choose failed")
    var req: Dictionary = r.get_effect_request().request
    for eff in req["effects"]:
        if eff["type"] == "money_delta":
            _assert(float(eff["value"]) != 9999.0, "R-01: runner effects affected by caller mutation")
    _mark_done()


func _test_r02_import_state_consistency() -> void:
    var cat: Dictionary = _load_fixture_catalog().catalog
    var r := Runner.new()
    var m := MockAdapter.new()
    r.setup(cat, 55, 66)
    # Run 1 completed event so counter advances to 2 on the next active event (R-02a)
    r.begin("r02_0", "travel", _base_ctx(4, "s0"), 0, "EVT_TRAVEL_AUTO_REPORT")
    r.submit_effect_result(m.apply_request(r.get_effect_request().request).receipt)
    r.ack_result()

    r.begin("r02_1", "travel", _base_ctx(5, "s1"), 0, "EVT_TRAVEL_ESCORT_CHECK")
    r.confirm_intro()
    r.choose("choice_escort")
    var req: Dictionary = r.get_effect_request().request
    var rec: Dictionary = m.apply_request(req).receipt
    r.submit_effect_result(rec)

    var base_state: Dictionary = r.export_state().state
    _assert(base_state["counter"] == 2 and base_state["active"]["instance_id"] == "evrun_000002", "R-02a: expected counter=2 and evrun_000002")
    var snap := r.get_debug_state()

    var bad_cases: Array = []

    # 1. Malformed types in active (must not crash with runtime error)
    var b_type1: Dictionary = U.deep_copy(base_state); b_type1["active"]["context"] = 123; bad_cases.append(b_type1)
    var b_type2: Dictionary = U.deep_copy(base_state); b_type2["active"]["eligible_choice_ids"] = "bad"; bad_cases.append(b_type2)
    var b_type3: Dictionary = U.deep_copy(base_state); b_type3["active"]["request"] = 999; bad_cases.append(b_type3)
    var b_type4: Dictionary = U.deep_copy(base_state); b_type4["active"]["choice_id"] = 42; bad_cases.append(b_type4)

    # 2. Category mismatch
    var b_cat: Dictionary = U.deep_copy(base_state); b_cat["active"]["category"] = "personal"; bad_cases.append(b_cat)

    # 3. eligible_choice_ids mismatch with active context (escort_count=0 -> choice_escort invalid)
    var b_elig: Dictionary = U.deep_copy(base_state)
    b_elig["active"]["context"]["escort_count"] = 0
    bad_cases.append(b_elig)

    # 4. request_id != evreq_<instance_id>
    var b_reqid: Dictionary = U.deep_copy(base_state)
    b_reqid["active"]["request"]["request_id"] = "evreq_other"
    b_reqid["active"]["receipt"]["request_id"] = "evreq_other"
    bad_cases.append(b_reqid)

    # 5. request.effects mismatch with event outcome definition
    var b_eff: Dictionary = U.deep_copy(base_state)
    b_eff["active"]["request"]["effects"] = [{"type": "money_delta", "value": 999}]
    b_eff["active"]["receipt"]["applied_effects"] = [{"type": "money_delta", "value": 999}]
    bad_cases.append(b_eff)

    # 6. counter / consumed_triggers mismatch
    var b_ctr: Dictionary = U.deep_copy(base_state); b_ctr["counter"] = 5; bad_cases.append(b_ctr)

    # 7. instance_id invalid format, > counter, OR < counter (R-02a past instance_id)
    var b_iid: Dictionary = U.deep_copy(base_state)
    b_iid["active"]["instance_id"] = "evrun_000099"
    b_iid["active"]["request"]["instance_id"] = "evrun_000099"
    b_iid["active"]["request"]["request_id"] = "evreq_evrun_000099"
    b_iid["active"]["receipt"]["request_id"] = "evreq_evrun_000099"
    bad_cases.append(b_iid)

    var b_past_iid: Dictionary = U.deep_copy(base_state)
    b_past_iid["active"]["instance_id"] = "evrun_000001"
    b_past_iid["active"]["request"]["instance_id"] = "evrun_000001"
    b_past_iid["active"]["request"]["request_id"] = "evreq_evrun_000001"
    b_past_iid["active"]["receipt"]["request_id"] = "evreq_evrun_000001"
    bad_cases.append(b_past_iid)

    # 8. history missing / day mismatch with context.day / last_day
    var b_hist: Dictionary = U.deep_copy(base_state); b_hist["history"] = {}; bad_cases.append(b_hist)
    var b_lday: Dictionary = U.deep_copy(base_state); b_lday["last_day"] = 99; bad_cases.append(b_lday)

    # 9. idle with non-empty counter or choice_id
    var r_idle := Runner.new()
    r_idle.setup(cat, 1, 2)
    var idle_state: Dictionary = r_idle.export_state().state
    var b_idle1: Dictionary = U.deep_copy(idle_state); b_idle1["counter"] = 1; bad_cases.append(b_idle1)
    var b_idle2: Dictionary = U.deep_copy(idle_state); b_idle2["active"]["choice_id"] = "x"; bad_cases.append(b_idle2)

    for idx in bad_cases.size():
        var res := r.import_state(bad_cases[idx])
        _assert(not res.ok, "R-02: bad state case %d should fail" % idx)
        _assert(U.deep_equal(r.get_debug_state(), snap), "R-02: state mutated on failed import %d" % idx)
    _mark_done()


func _test_r03_mock_ledger_and_effect_validation() -> void:
    var m := MockAdapter.new()
    var valid_req := {
        "schema_version": 1,
        "request_id": "evreq_evrun_000001",
        "instance_id": "evrun_000001",
        "event_id": "EVT_TRAVEL_ESCORT_CHECK",
        "outcome_id": "out_escort_safe",
        "effects": [
            {"type": "reputation_delta", "value": 2},
            {"type": "information_gain", "information_id": "info_bandit_watch"},
        ],
    }
    _assert(m.apply_request(valid_req).ok, "R-03: valid request failed")
    var snap_m := m.export_state()

    # Invalid effect types/args rejected on apply_request
    var bad_req1: Dictionary = U.deep_copy(valid_req)
    bad_req1["request_id"] = "evreq_evrun_000002"
    bad_req1["effects"] = [{"type": "cargo_delta", "product_id": "grain", "quantity": "two"}]
    _assert(not m.apply_request(bad_req1).ok, "R-03: bad cargo_delta quantity should fail")
    _assert(m.get_applied_count() == 1 and not m.has_receipt("evreq_evrun_000002"), "R-03: bad request mutated mock")

    var bad_req2: Dictionary = U.deep_copy(valid_req)
    bad_req2["request_id"] = "evreq_evrun_000003"
    bad_req2["effects"] = [{"type": "unknown_effect", "value": 1}]
    _assert(not m.apply_request(bad_req2).ok, "R-03: unknown effect should fail")

    # Tampered ledger import: applied_effects order swapped or invalid effect args
    var bad_state_order: Dictionary = U.deep_copy(snap_m)
    var rec_entry: Dictionary = bad_state_order["records"]["evreq_evrun_000001"]
    rec_entry["receipt"]["applied_effects"] = [
        {"type": "information_gain", "information_id": "info_bandit_watch"},
        {"type": "reputation_delta", "value": 2},
    ]
    _assert(not m.import_state(bad_state_order).ok, "R-03: swapped applied_effects order must fail import")
    _assert(U.deep_equal(m.export_state(), snap_m), "R-03: mock state mutated on failed import")

    var bad_state_eff: Dictionary = U.deep_copy(snap_m)
    bad_state_eff["records"]["evreq_evrun_000001"]["request"]["effects"] = [{"type": "flag_set", "flag_id": "f", "value": 123}]
    _assert(not m.import_state(bad_state_eff).ok, "R-03: invalid effect args in ledger must fail import")
    _assert(U.deep_equal(m.export_state(), snap_m), "R-03: mock state mutated on failed import (2)")
    _mark_done()


func _test_r04_outcome_weight_overflow() -> void:
    # 1. R-04a: Each outcome weight <= 1,000,000 (spec-valid individually), 2148 outcomes sum > INT32_MAX,
    # tested via Catalog.load_from_raw AND normal weighted draw begin(..., force_id=null) with 2 candidates!
    var raw := _minimal_raw()
    var normal_ev: Dictionary = U.deep_copy(raw["events"][0])
    normal_ev["id"] = "EVT_TRAVEL_NORMAL"
    normal_ev["weight"] = 100

    var huge_autos: Array = []
    for i in 2148:
        huge_autos.append({
            "id": "oa_%04d" % i,
            "weight": 1000000,
            "conditions": {"all": []},
            "result_dialog_id": "evt_res1",
            "effects": [],
        })
    var overflow_ev := {
        "id": "EVT_TRAVEL_AUTO_OVERFLOW",
        "category": "travel",
        "layer": "road",
        "tier": "common",
        "weight": 100,
        "conditions": {"all": []},
        "cooldown_days": 0,
        "intro_dialog_id": null,
        "choices": [],
        "auto_outcomes": huge_autos,
    }
    raw["events"] = [normal_ev, overflow_ev]
    var cat_res := Catalog.load_from_raw(raw, _minimal_csv())
    _assert(cat_res.ok, "R-04a: spec-valid individual weights catalog load failed")
    if not cat_res.ok:
        return

    var r_norm := Runner.new()
    r_norm.setup(cat_res.catalog, 77, 88)
    var snap_norm := r_norm.get_debug_state()
    # Normal weighted draw with 2 eligible candidates + none_weight=50 (would consume travel RNG if not checked upfront)
    var b_norm := r_norm.begin("r04a_norm", "travel", _base_ctx(1, "s1"), 50, null)
    _assert(not b_norm.ok and b_norm.code == "weight_overflow", "R-04a: normal draw auto_outcomes overflow should fail")
    _assert(U.deep_equal(r_norm.get_debug_state(), snap_norm), "R-04a: normal draw mutated state/RNG/history on overflow")

    # 2. Force-id auto_outcomes overflow & choice outcomes overflow
    var cat: Dictionary = _load_fixture_catalog().catalog
    var ev_choice: Dictionary = cat["events"]["EVT_TRAVEL_ESCORT_CHECK"]
    ev_choice["choices"][0]["outcomes"][0]["weight"] = 1500000000
    ev_choice["choices"][0]["outcomes"][1]["weight"] = 1500000000

    var ev_auto: Dictionary = cat["events"]["EVT_TRAVEL_AUTO_REPORT"]
    var oc2: Dictionary = U.deep_copy(ev_auto["auto_outcomes"][0])
    oc2["id"] = "out_clear_road_2"
    ev_auto["auto_outcomes"][0]["weight"] = 1500000000
    oc2["weight"] = 1500000000
    ev_auto["auto_outcomes"].append(oc2)

    var r := Runner.new()
    r.setup(cat, 7, 8)
    var snap_idle := r.get_debug_state()
    var b_auto := r.begin("r04_auto", "travel", _base_ctx(1, "s1"), 0, "EVT_TRAVEL_AUTO_REPORT")
    _assert(not b_auto.ok and b_auto.code == "weight_overflow", "R-04: forced auto_outcomes weight overflow should fail")
    _assert(U.deep_equal(r.get_debug_state(), snap_idle), "R-04: runner state/RNG mutated on forced overflow")

    _assert(r.begin("r04_ch", "travel", _base_ctx(2, "s1"), 0, "EVT_TRAVEL_ESCORT_CHECK").ok, "R-04: begin choice event failed")
    _assert(r.confirm_intro().ok, "R-04: confirm_intro failed")
    var snap_choice := r.get_debug_state()
    var c_res := r.choose("choice_escort")
    _assert(not c_res.ok and c_res.code == "weight_overflow", "R-04: choice outcomes weight overflow should fail")
    _assert(U.deep_equal(r.get_debug_state(), snap_choice), "R-04: runner state/RNG mutated on choice outcomes overflow")
    _mark_done()


func _test_r05_rng_repro_and_rejected_restore() -> void:
    var cat: Dictionary = _load_fixture_catalog().catalog
    var r := Runner.new()
    var m := MockAdapter.new()
    r.setup(cat, 111, 222)

    # 1. Travel draw does not change personal RNG; personal draw does not change travel RNG
    var personal_before: Dictionary = U.deep_copy(r.get_debug_state()["rng"]["personal"])
    r.begin("r05_t1", "travel", _base_ctx(1, "s1"), 100)
    if r.get_phase() == "intro_pending":
        r.confirm_intro()
    if r.get_phase() == "choice_pending":
        r.choose("choice_escort")
    if r.get_phase() == "effect_pending":
        r.submit_effect_result(m.apply_request(r.get_effect_request().request).receipt)
        r.ack_result()
    _assert(U.deep_equal(r.get_debug_state()["rng"]["personal"], personal_before), "R-05: personal RNG changed during travel draw")

    var travel_before: Dictionary = U.deep_copy(r.get_debug_state()["rng"]["travel"])
    r.begin("r05_p1", "personal", _base_ctx(2, "s1"), 100)
    if r.get_phase() == "intro_pending":
        r.confirm_intro()
    if r.get_phase() == "choice_pending":
        r.choose("choice_listen")
    if r.get_phase() == "effect_pending":
        r.submit_effect_result(m.apply_request(r.get_effect_request().request).receipt)
        r.ack_result()
    _assert(U.deep_equal(r.get_debug_state()["rng"]["travel"], travel_before), "R-05: travel RNG changed during personal draw")

    # 2. Global RNG non-interference with fixed seed (test-only control RNG call)
    seed(98765)
    var expected_global_1: int = randi()
    var expected_global_2: int = randi()

    seed(98765)
    var r_g := Runner.new()
    r_g.setup(cat, 333, 444)
    r_g.begin("r05_g1", "travel", _base_ctx(1, "s1"), 50)
    if r_g.get_phase() == "intro_pending":
        r_g.confirm_intro()
    if r_g.get_phase() == "choice_pending":
        r_g.choose("choice_escort")
    if r_g.get_phase() == "effect_pending":
        r_g.submit_effect_result(m.apply_request(r_g.get_effect_request().request).receipt)
        r_g.ack_result()
    _assert(randi() == expected_global_1 and randi() == expected_global_2, "R-05: global RNG interfered by event runner")

    # 3. Actual draw invariance when JSON events and outcomes order is reversed
    var raw_fwd: Dictionary = JSON.parse_string(FileAccess.open("res://data/events/fixtures/ev1a_events.json", FileAccess.READ).get_as_text())
    var raw_rev: Dictionary = U.deep_copy(raw_fwd)
    raw_rev["events"].reverse()
    raw_rev["events"][raw_rev["events"].size() - 1]["choices"][0]["outcomes"].reverse()
    var cat_fwd: Dictionary = Catalog.load_from_raw(raw_fwd, {
        "res://data/events/fixtures/dialogs/travel_dialogs.csv": FileAccess.open("res://data/events/fixtures/dialogs/travel_dialogs.csv", FileAccess.READ).get_as_text(),
        "res://data/events/fixtures/dialogs/personal_dialogs.csv": FileAccess.open("res://data/events/fixtures/dialogs/personal_dialogs.csv", FileAccess.READ).get_as_text(),
    }).catalog
    var cat_rev: Dictionary = Catalog.load_from_raw(raw_rev, {
        "res://data/events/fixtures/dialogs/travel_dialogs.csv": FileAccess.open("res://data/events/fixtures/dialogs/travel_dialogs.csv", FileAccess.READ).get_as_text(),
        "res://data/events/fixtures/dialogs/personal_dialogs.csv": FileAccess.open("res://data/events/fixtures/dialogs/personal_dialogs.csv", FileAccess.READ).get_as_text(),
    }).catalog
    var rf1 := Runner.new(); var rf2 := Runner.new()
    rf1.setup(cat_fwd, 2026, 2027)
    rf2.setup(cat_rev, 2026, 2027)
    var m_inv := MockAdapter.new()
    for i in 20:
        var c := _base_ctx(i + 1, "scope_%d" % i)
        var b1 := rf1.begin("inv_%d" % i, "travel", c, 30)
        var b2 := rf2.begin("inv_%d" % i, "travel", c, 30)
        _assert(b1.outcome == b2.outcome and b1.event_id == b2.event_id, "R-05: order invariance event mismatch at %d" % i)
        if rf1.get_phase() == "intro_pending":
            rf1.confirm_intro(); rf2.confirm_intro()
        if rf1.get_phase() == "choice_pending":
            var ch1 := rf1.choose("choice_escort")
            var ch2 := rf2.choose("choice_escort")
            _assert(ch1.outcome_id == ch2.outcome_id, "R-05: order invariance outcome mismatch at %d" % i)
        if rf1.get_phase() == "effect_pending":
            var rec_i: Dictionary = m_inv.apply_request(rf1.get_effect_request().request).receipt
            rf1.submit_effect_result(rec_i); rf2.submit_effect_result(rec_i)
            rf1.ack_result(); rf2.ack_result()

    # 4. Rejected effect request save/restore
    var r_rej := Runner.new()
    var m_rej := MockAdapter.new()
    m_rej.set_reject_mode(true, "insufficient_funds")
    r_rej.setup(cat, 88, 99)
    r_rej.begin("r05_rej", "personal", _base_ctx(10, "s1"), 0, "EVT_PERSONAL_FESTIVAL_RUMOR")
    r_rej.confirm_intro()
    r_rej.choose("choice_listen")
    var req_rej: Dictionary = r_rej.get_effect_request().request
    var rec_rej: Dictionary = m_rej.apply_request(req_rej).receipt
    r_rej.submit_effect_result(rec_rej)

    var saved_r_rej := JSON.stringify(r_rej.export_state().state)
    var saved_m_rej := JSON.stringify(m_rej.export_state())
    var r_rej2 := Runner.new()
    var m_rej2 := MockAdapter.new()
    r_rej2.setup(cat, 1, 1)
    _assert(r_rej2.import_state(JSON.parse_string(saved_r_rej)).ok, "R-05: rejected runner import failed")
    _assert(m_rej2.import_state(JSON.parse_string(saved_m_rej)).ok, "R-05: rejected mock import failed")
    var v_rej: Dictionary = r_rej2.get_view().view
    _assert(v_rej["effect_status"] == "rejected" and v_rej["result_lines"].is_empty() and v_rej["reason"] == "insufficient_funds", "R-05: rejected view mismatch after restore")
    _assert(m_rej2.get_applied_count() == 0, "R-05: rejected applied_count must stay 0")
    var resend_rej := m_rej2.apply_request(req_rej)
    _assert(resend_rej.ok and resend_rej.idempotent and resend_rej.receipt["status"] == "rejected" and m_rej2.get_applied_count() == 0, "R-05: rejected idempotent resend mismatch")

    # 5. R-05a: premature return without _mark_done() must NOT be treated as passed
    var saved_completed := _case_completed
    var aborted_res := _execute_case_callable("ABORT_CHECK", func(): return, false)
    _case_completed = saved_completed
    _assert(aborted_res.status == "NG", "R-05a: premature test abort must return NG")

    _mark_done()
