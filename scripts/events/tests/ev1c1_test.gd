extends SceneTree
## EV-1c-1 会話ステージ拡張 自動検証スイート (`scripts/events/tests/ev1c1_test.gd`)
##
## 実行: godot --headless --path . --script res://scripts/events/tests/ev1c1_test.gd
## B-01〜B-04 (U1), C-01〜C-05 (U2), D-01〜D-03 (U3) を順次拡充・全件検証する。

const U = preload("res://scripts/events/event_util.gd")
const Catalog = preload("res://scripts/events/event_catalog.gd")
const Runner = preload("res://scripts/events/event_runner.gd")
const MockAdapter = preload("res://scripts/events/event_mock_adapter.gd")
const DialogStage = preload("res://scripts/events/event_dialog_stage.gd")
const ControllerScript = preload("res://scripts/events/lab/event_lab_controller.gd")

const EXPECTED_EV1A_DIGEST := "87eed7ed6e113b8ee58ab440b215804e6fd34e40daef7bf42a24e8283e64cdf0"
const EXPECTED_EV1B_DIGEST := "41336bbcf13adce6a801576f23766f3401cf0fc24d0b5fa6b0b22299fd160386"

const EXPECTED_CASE_IDS := [
    "B-01", "B-02", "B-03", "B-04",
]

var _results: Array = []
var _failures: Array[String] = []
var _case_completed: bool = false


func _init() -> void:
    _run_all()


func _run_all() -> void:
    _run_case("B-01", _test_b01_legacy_compat_and_digest)
    _run_case("B-02", _test_b02_stage_csv_parse_and_resolution)
    _run_case("B-03", _test_b03_csv_and_stage_anomalies)
    _run_case("B-04", _test_b04_view_immutability_and_digest_guard)

    var executed_ids: Array[String] = []
    for r in _results:
        executed_ids.append(String(r.id))
    for req_id in EXPECTED_CASE_IDS:
        if not executed_ids.has(req_id):
            _failures.append("missing expected test case: %s" % req_id)

    print("=== EV-1c-1 TEST SUMMARY ===")
    for r in _results:
        print("[%s] %s - %s" % [r.status, r.id, r.detail])

    if _failures.is_empty():
        print("ALL %d/%d CASES PASSED" % [_results.size(), EXPECTED_CASE_IDS.size()])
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


func _minimal_event_raw(intro_id = "evt_intro", label_id: String = "evt_lbl1", result_id: String = "evt_res1") -> Dictionary:
    return {
        "schema_version": 1,
        "dialog_files": ["res://data/events/fixtures/dialogs/stage_test.csv"],
        "events": [
            {
                "id": "EVT_STAGE_TEST",
                "category": "travel",
                "layer": "L1",
                "tier": "minor",
                "weight": 10,
                "conditions": {"all": []},
                "cooldown_days": 0,
                "intro_dialog_id": intro_id,
                "choices": [
                    {
                        "id": "choice_ok",
                        "label_dialog_id": label_id,
                        "conditions": {"all": []},
                        "outcomes": [
                            {
                                "id": "out_ok",
                                "weight": 10,
                                "conditions": {"all": []},
                                "result_dialog_id": result_id,
                                "effects": [],
                            }
                        ],
                    }
                ],
                "auto_outcomes": [],
            }
        ],
    }


func _test_b01_legacy_compat_and_digest() -> void:
    var r1a := Catalog.load_from_json_file("res://data/events/fixtures/ev1a_events.json")
    _assert(r1a.ok, "B-01: ev1a_events.json load failed: %s" % r1a.get("message", ""))
    _assert(r1a.catalog["digest"] == EXPECTED_EV1A_DIGEST, "B-01: ev1a digest changed: %s" % r1a.catalog["digest"])

    var r1b := Catalog.load_from_json_file("res://data/events/fixtures/ev1b/ev1b_presentation_fixture.json")
    _assert(r1b.ok, "B-01: ev1b_presentation_fixture.json load failed: %s" % r1b.get("message", ""))
    _assert(r1b.catalog["digest"] == EXPECTED_EV1B_DIGEST, "B-01: ev1b digest changed: %s" % r1b.catalog["digest"])

    # Legacy 5-column rows must have exact 4 keys (seq/speaker/text/portrait only; no stage key)
    var expected_legacy_keys := ["seq", "speaker", "text", "portrait"]
    for cat in [r1a.catalog, r1b.catalog]:
        for did in cat["dialogs"].keys():
            for row in cat["dialogs"][did]:
                _assert(U.check_exact_keys(row, expected_legacy_keys) == "", "B-01: legacy row keys altered in %s" % did)
                _assert(not row.has("stage"), "B-01: legacy row must not contain stage")

    # Legacy 5-column keeps whitespace cells and empty portrait means empty (not carried over)
    var legacy_csv := "id,seq,speaker,text,portrait\n"
    legacy_csv += "evt_intro,10,マルク,  先頭末尾空白  ,res://ui/portraits/guide.png\n"
    legacy_csv += "evt_intro,20,護衛,2行目,\n"
    legacy_csv += "evt_lbl1,10,,選ぶ,\n"
    legacy_csv += "evt_res1,10,,結果,\n"
    var raw := _minimal_event_raw()
    raw["dialog_files"] = ["res://data/events/fixtures/dialogs/legacy_only.csv"]
    var r_leg := Catalog.load_from_raw(raw, {"res://data/events/fixtures/dialogs/legacy_only.csv": legacy_csv}, "mem")
    _assert(r_leg.ok, "B-01: legacy load failed: %s" % r_leg.get("message", ""))
    var rows: Array = r_leg.catalog["dialogs"]["evt_intro"]
    _assert(rows[0]["text"] == "  先頭末尾空白  ", "B-01: legacy text whitespace altered")
    _assert(rows[0]["portrait"] == "res://ui/portraits/guide.png", "B-01: legacy portrait mismatch")
    _assert(rows[1]["portrait"] == "", "B-01: legacy empty portrait must clear (not persist)")
    _assert(not rows[0].has("stage") and not rows[1].has("stage"), "B-01: legacy rows must not carry stage")

    _mark_done()


func _test_b02_stage_csv_parse_and_resolution() -> void:
    var stage_path := "res://data/events/fixtures/dialogs/stage_main.csv"
    var legacy_path := "res://data/events/fixtures/dialogs/legacy_mix.csv"
    var raw := _minimal_event_raw("evt_stage_intro", "evt_lbl_stage", "evt_stage_res")
    raw["dialog_files"] = [stage_path, legacy_path]
    # Add second event referencing legacy CSV and auto outcome
    raw["events"].append({
        "id": "EVT_LEGACY_IN_SAME_CATALOG",
        "category": "personal",
        "layer": "L1",
        "tier": "minor",
        "weight": 10,
        "conditions": {"all": []},
        "cooldown_days": 0,
        "intro_dialog_id": null,
        "choices": [],
        "auto_outcomes": [
            {
                "id": "out_leg",
                "weight": 10,
                "conditions": {"all": []},
                "result_dialog_id": "evt_leg_res",
                "effects": [],
            }
        ],
    })

    # BOM + CRLF + interleaved IDs + intentionally out-of-order seq + quoted comma/double-quote
    var csv_stage := "\ufeffid,seq,speaker,text,portrait,portrait_left,portrait_right,active_side,background\r\n"
    # Note: out-of-order seq (40 before 10, interleaved with evt_other and evt_stage_res)
    csv_stage += "evt_stage_intro,40,マルク,\"\"\"よし\"\", 進もう\",res://ui/portraits/guide.png,CLEAR,,right,res://data/events/fixtures/ev1c1/art/bg2.WEBP\r\n"
    csv_stage += "evt_other,10,商人,別ID開始状態,,,,,\r\n"
    csv_stage += "evt_stage_res,10,,別のIDは初期空,,,,none,\r\n"
    csv_stage += "evt_stage_intro,20,護衛,道は開けています。,,,,right,\r\n"
    csv_stage += "evt_stage_intro,10,マルク,街道はどうだ？,,res://data/events/fixtures/ev1c1/art/left1.png,res://data/events/fixtures/ev1c1/art/right1.jpg,left,res://data/events/fixtures/ev1c1/art/bg1.PNG\r\n"
    csv_stage += "evt_stage_intro,30,,風だけが通り過ぎる。（active_side空欄はnoneで保持しない）,,,,,\r\n"
    # Compatibility: portrait sets left ONLY when portrait_left is empty; portrait_left=CLEAR or explicit path overrides portrait
    csv_stage += "evt_stage_intro,35,案内人,互換portrait補助,res://ui/portraits/guide.png,,,,\r\n"
    csv_stage += "evt_stage_intro,45,マルク,左枠明示優先,res://ui/portraits/guide.png,res://data/events/fixtures/ev1c1/art/left2.png,,left,\r\n"
    csv_stage += "evt_stage_intro,50,,全消去＆背景消去,,CLEAR,CLEAR,none,CLEAR\r\n"
    csv_stage += "evt_lbl_stage,10,,進む,,,,,\r\n"

    var csv_legacy := "id,seq,speaker,text,portrait\n"
    csv_legacy += "evt_leg_res,10,商人,混在旧5列行,res://ui/portraits/guide.png\n"

    var res := Catalog.load_from_raw(raw, {stage_path: csv_stage, legacy_path: csv_legacy}, "mem_mix")
    _assert(res.ok, "B-02: mixed 9-col/5-col load failed: %s" % res.get("message", ""))
    var cat: Dictionary = res.catalog

    # Legacy file inside same catalog stays 4-key without stage
    var leg_row: Dictionary = cat["dialogs"]["evt_leg_res"][0]
    _assert(U.check_exact_keys(leg_row, ["seq", "speaker", "text", "portrait"]) == "", "B-02: mixed legacy row keys mismatch")

    var intro: Array = cat["dialogs"]["evt_stage_intro"]
    _assert(intro.size() == 7, "B-02: expected 7 sorted intro rows")
    var expected_stage_row_keys := ["seq", "speaker", "text", "portrait", "stage"]
    var expected_stage_inner_keys := ["left", "right", "background", "active_side"]
    for row in intro:
        _assert(U.check_exact_keys(row, expected_stage_row_keys) == "", "B-02: stage row leaked internal keys: %s" % str(row.keys()))
        _assert(U.check_exact_keys(row["stage"], expected_stage_inner_keys) == "", "B-02: stage inner keys mismatch")

    # seq=10
    _assert(intro[0]["seq"] == 10 and intro[0]["stage"] == {
        "left": "res://data/events/fixtures/ev1c1/art/left1.png",
        "right": "res://data/events/fixtures/ev1c1/art/right1.jpg",
        "background": "res://data/events/fixtures/ev1c1/art/bg1.PNG",
        "active_side": "left",
    }, "B-02: seq 10 stage mismatch: %s" % str(intro[0]["stage"]))

    # seq=20: empty cells keep left/right/bg; active_side=right
    _assert(intro[1]["seq"] == 20 and intro[1]["stage"] == {
        "left": "res://data/events/fixtures/ev1c1/art/left1.png",
        "right": "res://data/events/fixtures/ev1c1/art/right1.jpg",
        "background": "res://data/events/fixtures/ev1c1/art/bg1.PNG",
        "active_side": "right",
    }, "B-02: seq 20 stage mismatch: %s" % str(intro[1]["stage"]))

    # seq=30: empty active_side becomes "none" (NOT carried over), left/right/bg retained, empty speaker allowed
    _assert(intro[2]["seq"] == 30 and intro[2]["speaker"] == "" and intro[2]["stage"] == {
        "left": "res://data/events/fixtures/ev1c1/art/left1.png",
        "right": "res://data/events/fixtures/ev1c1/art/right1.jpg",
        "background": "res://data/events/fixtures/ev1c1/art/bg1.PNG",
        "active_side": "none",
    }, "B-02: seq 30 stage mismatch")

    # seq=35: compat portrait updates left ONLY, keeps right & bg, active_side="" -> none
    _assert(intro[3]["seq"] == 35 and intro[3]["stage"] == {
        "left": "res://ui/portraits/guide.png",
        "right": "res://data/events/fixtures/ev1c1/art/right1.jpg",
        "background": "res://data/events/fixtures/ev1c1/art/bg1.PNG",
        "active_side": "none",
    }, "B-02: seq 35 compat portrait stage mismatch: %s" % str(intro[3]["stage"]))

    # seq=40: portrait_left=CLEAR overrides portrait=guide.png, right kept, background replaced
    _assert(intro[4]["seq"] == 40 and intro[4]["text"] == "\"よし\", 進もう" and intro[4]["stage"] == {
        "left": "",
        "right": "res://data/events/fixtures/ev1c1/art/right1.jpg",
        "background": "res://data/events/fixtures/ev1c1/art/bg2.WEBP",
        "active_side": "right",
    }, "B-02: seq 40 CLEAR priority stage mismatch: %s" % str(intro[4]["stage"]))

    # seq=45: explicit portrait_left overrides compat portrait
    _assert(intro[5]["seq"] == 45 and intro[5]["stage"] == {
        "left": "res://data/events/fixtures/ev1c1/art/left2.png",
        "right": "res://data/events/fixtures/ev1c1/art/right1.jpg",
        "background": "res://data/events/fixtures/ev1c1/art/bg2.WEBP",
        "active_side": "left",
    }, "B-02: seq 45 explicit portrait_left priority mismatch: %s" % str(intro[5]["stage"]))

    # seq=50: left/right/bg CLEAR
    _assert(intro[6]["seq"] == 50 and intro[6]["stage"] == {
        "left": "",
        "right": "",
        "background": "",
        "active_side": "none",
    }, "B-02: seq 50 CLEAR mismatch: %s" % str(intro[5]["stage"]))

    # Separate IDs start fresh empty (no bleed from evt_stage_intro)
    var res_rows: Array = cat["dialogs"]["evt_stage_res"]
    _assert(res_rows[0]["stage"] == {"left": "", "right": "", "background": "", "active_side": "none"}, "B-02: evt_stage_res must start empty")
    var other_rows: Array = cat["dialogs"]["evt_other"]
    _assert(other_rows[0]["stage"] == {"left": "", "right": "", "background": "", "active_side": "none"}, "B-02: evt_other must start empty")

    _mark_done()


func _test_b03_csv_and_stage_anomalies() -> void:
    var p := "res://data/events/fixtures/dialogs/stage_bad.csv"
    var raw := _minimal_event_raw()
    raw["dialog_files"] = [p]
    var h9 := "id,seq,speaker,text,portrait,portrait_left,portrait_right,active_side,background\n"
    var ok_tail := "evt_lbl1,10,,選ぶ,,,,,\nevt_res1,10,,結果,,,,,\n"
    var ok_head := "evt_intro,10,話者,導入文,,res://ui/portraits/guide.png,,,\n"

    var bad_csvs := {
        "unknown_header": "id,seq,speaker,text,portrait,portrait_left,portrait_right,active_side,extra\nevt_intro,10,,a,,,,,\n" + ok_tail,
        "dup_header": "id,seq,speaker,text,portrait,portrait_left,portrait_left,active_side,background\nevt_intro,10,,a,,,,,\n" + ok_tail,
        "missing_header_col": "id,seq,speaker,text,portrait,portrait_left,portrait_right,active_side\nevt_intro,10,,a,,,,\n" + ok_tail,
        "swapped_header_col": "id,seq,speaker,text,portrait,portrait_right,portrait_left,active_side,background\nevt_intro,10,,a,,,,,\n" + ok_tail,
        "col_count_short": h9 + ok_head + "evt_intro,20,,short,,,\n" + ok_tail,
        "col_count_long": h9 + ok_head + "evt_intro,20,,long,,,,,,extra\n" + ok_tail,
        "legacy_6cols": "id,seq,speaker,text,portrait\nevt_intro,10,,a,,extra\nevt_lbl1,10,,b,\nevt_res1,10,,c,\n",
        "dup_id_seq": h9 + ok_head + "evt_intro,10,,dup,,,,,\n" + ok_tail,
        "neg_seq": h9 + "evt_intro,-1,,neg,,,,,\n" + ok_tail,
        "empty_text": h9 + "evt_intro,10,,\"\",,,,,\n" + ok_tail,
        "dev_speaker": h9 + "evt_intro,10,DEV,hi,,,,,\n" + ok_tail,
        "bad_quote": h9 + "evt_intro,10,,\"unclosed,,,,,\n" + ok_tail,
        "left_http": h9 + "evt_intro,10,,a,,http://example.com/a.png,,,\n" + ok_tail,
        "left_user": h9 + "evt_intro,10,,a,,user://a.png,,,\n" + ok_tail,
        "left_abs": h9 + "evt_intro,10,,a,,/tmp/a.png,,,\n" + ok_tail,
        "left_dotdot": h9 + "evt_intro,10,,a,,res://data/../ui/a.png,,,\n" + ok_tail,
        "right_empty_seg": h9 + "evt_intro,10,,a,,,res://ui//a.png,,\n" + ok_tail,
        "right_trailing_slash": h9 + "evt_intro,10,,a,,,res://ui/,,\n" + ok_tail,
        "bg_backslash": h9 + "evt_intro,10,,a,,,,,res://ui\\a.png\n" + ok_tail,
        "left_ctrl_char": h9 + "evt_intro,10,,a,,res://ui/\ta.png,,,\n" + ok_tail,
        "right_bad_ext": h9 + "evt_intro,10,,a,,,res://ui/a.txt,,\n" + ok_tail,
        "bg_space_pad": h9 + "evt_intro,10,,a,,,,, res://ui/a.png\n" + ok_tail,
        "clear_lowercase": h9 + "evt_intro,10,,a,,clear,,,\n" + ok_tail,
        "portrait_clear": h9 + "evt_intro,10,,a,CLEAR,,,,\n" + ok_tail,
        "portrait9_bad_ext": h9 + "evt_intro,10,,a,res://ui/a.tscn,,,,\n" + ok_tail,
        "portrait9_dotdot": h9 + "evt_intro,10,,a,res://ui/../a.png,,,,\n" + ok_tail,
        "legacy_portrait_http": "id,seq,speaker,text,portrait\nevt_intro,10,,a,http://x.png\nevt_lbl1,10,,b,\nevt_res1,10,,c,\n",
        "legacy_portrait_user": "id,seq,speaker,text,portrait\nevt_intro,10,,a,user://x.png\nevt_lbl1,10,,b,\nevt_res1,10,,c,\n",
        "active_side_upper": h9 + ok_head + "evt_intro,20,,a,,,,LEFT,\n" + ok_tail,
        "active_side_space": h9 + ok_head + "evt_intro,20,,a,,,, left,\n" + ok_tail,
        "active_side_unknown": h9 + ok_head + "evt_intro,20,,a,,,,both,\n" + ok_tail,
        "active_left_empty_start": h9 + "evt_intro,10,,a,,,,left,\n" + ok_tail,
        "active_right_empty": h9 + ok_head + "evt_intro,20,,a,,,,right,\n" + ok_tail,
        "active_left_after_clear": h9 + ok_head + "evt_intro,20,,a,,CLEAR,,left,\n" + ok_tail,
        "active_right_empty_seq_order": h9 + "evt_intro,20,,second,,,,right,\nevt_intro,10,,first,,,,,\n" + ok_tail,
        "label_has_left": h9 + ok_head + "evt_lbl1,10,,選ぶ,,res://ui/portraits/guide.png,,,\nevt_res1,10,,結果,,,,,\n",
        "label_has_right": h9 + ok_head + "evt_lbl1,10,,選ぶ,,,res://ui/portraits/guide.png,,\nevt_res1,10,,結果,,,,,\n",
        "label_has_clear_left": h9 + ok_head + "evt_lbl1,10,,選ぶ,,CLEAR,,,\nevt_res1,10,,結果,,,,,\n",
        "label_has_active_none": h9 + ok_head + "evt_lbl1,10,,選ぶ,,,,none,\nevt_res1,10,,結果,,,,,\n",
        "label_has_bg": h9 + ok_head + "evt_lbl1,10,,選ぶ,,,,,res://ui/portraits/guide.png\nevt_res1,10,,結果,,,,,\n",
        "label_has_speaker": h9 + ok_head + "evt_lbl1,10,マルク,選ぶ,,,,,\nevt_res1,10,,結果,,,,,\n",
        "label_has_portrait": h9 + ok_head + "evt_lbl1,10,,選ぶ,res://ui/portraits/guide.png,,,,\nevt_res1,10,,結果,,,,,\n",
        "label_multiline": h9 + ok_head + "evt_lbl1,10,,選ぶ1,,,,,\nevt_lbl1,20,,選ぶ2,,,,,\nevt_res1,10,,結果,,,,,\n",
        "valid_then_invalid_later": h9 + ok_head + "evt_intro,20,,valid,,,,,\n" + ok_tail + "evt_extra,10,,bad,,,,LEFT,\n",
    }

    for k in bad_csvs.keys():
        var r := Catalog.load_from_raw(raw, {p: bad_csvs[k]}, "mem_bad")
        _assert(not r.ok, "B-03: case '%s' must be rejected" % k)
        _assert(not r.has("catalog"), "B-03: case '%s' must not return partial catalog" % k)
        _assert(String(r.get("message", "")).find(p) >= 0 or String(r.get("message", "")).find("evt_") >= 0, "B-03: case '%s' missing location in message: %s" % [k, r.get("message", "")])

    # Syntactically valid missing image file path (.png/.webp/.jpg/.jpeg case-insensitive) must load cleanly at catalog time
    var missing_ok_csv := h9 + "evt_intro,10,人物,導入,,res://data/events/fixtures/ev1c1/art/not_exist_yet.JpEg,res://data/events/fixtures/ev1c1/art/not_exist_2.webp,left,res://data/events/fixtures/ev1c1/art/no_bg.JPG\n" + ok_tail
    var r_ok_missing := Catalog.load_from_raw(raw, {p: missing_ok_csv}, "mem_missing_img_ok")
    _assert(r_ok_missing.ok, "B-03: syntactically valid nonexistent image path must pass catalog load: %s" % r_ok_missing.get("message", ""))

    # Controller rejects bad catalog path cleanly and refuses execution (not left with broken partial catalog)
    var ctrl: Object = ControllerScript.new()
    _assert(ctrl.initialize_session(ControllerScript.DEFAULT_CATALOG_PATH, "12345", "67890").ok, "B-03: init valid failed")
    var bad_sess: Dictionary = ctrl.initialize_session("res://data/events/fixtures/ev1c1/does_not_exist.json", "12345", "67890")
    _assert(not bad_sess.ok, "B-03: bad catalog init must fail")
    _assert(not ctrl.is_catalog_loaded(), "B-03: failed catalog init must mark catalog unloaded")
    _assert(not ctrl.trigger_draw().ok, "B-03: draw must fail when catalog failed to load")

    _mark_done()


func _test_b04_view_immutability_and_digest_guard() -> void:
    var p := "res://data/events/fixtures/dialogs/stage_b04.csv"
    var raw := _minimal_event_raw()
    raw["dialog_files"] = [p]
    var h9 := "id,seq,speaker,text,portrait,portrait_left,portrait_right,active_side,background\n"
    var csv_a := h9
    csv_a += "evt_intro,10,マルク,1行目,,res://ui/portraits/guide.png,,left,res://data/events/fixtures/ev1c1/art/bg1.png\n"
    csv_a += "evt_intro,20,護衛,2行目,,,res://ui/portraits/guide.png,right,\n"
    csv_a += "evt_lbl1,10,,進む,,,,,\n"
    csv_a += "evt_res1,10,,完了,,CLEAR,CLEAR,none,CLEAR\n"

    var cat_a_res := Catalog.load_from_raw(raw, {p: csv_a}, "res://data/events/fixtures/ev1c1/test_b04.json")
    _assert(cat_a_res.ok, "B-04: cat_a load failed: %s" % cat_a_res.get("message", ""))
    var cat_a: Dictionary = cat_a_res.catalog

    # Runner get_view returns deep copy; mutating returned dict must NOT affect catalog or subsequent get_view calls
    var runner := Runner.new()
    _assert(runner.setup(cat_a, 12345, 67890).ok, "B-04: runner setup failed")
    _assert(runner.begin("trig_1", "travel", {"day": 10, "scope_id": "r1"}, 0, null).ok, "B-04: begin failed")

    var gv1 := runner.get_view()
    _assert(gv1.ok, "B-04: get_view 1 failed")
    var orig_stage_0: Dictionary = U.deep_copy(gv1.view["intro_lines"][0]["stage"])
    var orig_stage_1: Dictionary = U.deep_copy(gv1.view["intro_lines"][1]["stage"])
    # Mutate gv1 deeply
    gv1.view["intro_lines"][0]["stage"]["left"] = "TAMPERED"
    gv1.view["intro_lines"][1]["stage"]["active_side"] = "TAMPERED"

    # Re-fetch get_view (simulating back/re-render) -> must be untouched
    var gv2 := runner.get_view()
    _assert(gv2.ok, "B-04: get_view 2 failed")
    _assert(U.deep_equal(gv2.view["intro_lines"][0]["stage"], orig_stage_0), "B-04: mutating view affected line 0")
    _assert(U.deep_equal(gv2.view["intro_lines"][1]["stage"], orig_stage_1), "B-04: mutating view affected line 1")
    _assert(U.deep_equal(cat_a["dialogs"]["evt_intro"][0]["stage"], orig_stage_0), "B-04: mutating view leaked to catalog")

    # Changing image column or active_side alters catalog digest
    var csv_img_chg := csv_a.replace("bg1.png", "bg2.png")
    var cat_b_res := Catalog.load_from_raw(raw, {p: csv_img_chg}, "res://data/events/fixtures/ev1c1/test_b04.json")
    _assert(cat_b_res.ok and cat_b_res.catalog["digest"] != cat_a["digest"], "B-04: changing background image must change digest")

    var csv_act_chg := csv_a.replace(",left,", ",none,")
    var cat_c_res := Catalog.load_from_raw(raw, {p: csv_act_chg}, "res://data/events/fixtures/ev1c1/test_b04.json")
    _assert(cat_c_res.ok and cat_c_res.catalog["digest"] != cat_a["digest"], "B-04: changing active_side must change digest")

    # Checkpoint saved on cat_a must be rejected by controller loaded with cat_b digest
    var ctrl: Object = ControllerScript.new()
    # Setup with in-memory loaded cat_a equivalent via catalog replacement on valid session
    _assert(ctrl.initialize_session(ControllerScript.DEFAULT_CATALOG_PATH, "12345", "67890").ok, "B-04: ctrl init failed")
    _assert(ctrl.save_checkpoint().ok, "B-04: ctrl save failed")
    var cp_a: Dictionary = U.deep_copy(ctrl._checkpoint)
    cp_a["lab_meta"]["catalog_digest"] = cat_a["digest"]
    var rej: Dictionary = ctrl.restore_checkpoint(cp_a)
    _assert(not rej.ok and rej.code == "checkpoint_catalog_mismatch", "B-04: old digest checkpoint must be rejected: %s" % str(rej))

    _mark_done()
