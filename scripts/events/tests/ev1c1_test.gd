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
const PresScene = preload("res://scenes/event_lab/event_presentation.tscn")
const LabScene = preload("res://scenes/event_lab/event_lab.tscn")

const EXPECTED_EV1A_DIGEST := "87eed7ed6e113b8ee58ab440b215804e6fd34e40daef7bf42a24e8283e64cdf0"
const EXPECTED_EV1B_DIGEST := "41336bbcf13adce6a801576f23766f3401cf0fc24d0b5fa6b0b22299fd160386"

const EXPECTED_CASE_IDS := [
    "B-01", "B-02", "B-03", "B-04",
    "C-01", "C-02", "C-03", "C-04", "C-05",
    "D-01", "D-02", "D-03",
]

var _results: Array = []
var _failures: Array[String] = []
var _case_completed: bool = false


func _initialize() -> void:
    await _run_all()


func _run_all() -> void:
    await process_frame
    await _run_case("B-01", _test_b01_legacy_compat_and_digest)
    await _run_case("B-02", _test_b02_stage_csv_parse_and_resolution)
    await _run_case("B-03", _test_b03_csv_and_stage_anomalies)
    await _run_case("B-04", _test_b04_view_immutability_and_digest_guard)
    await _run_case("C-01", _test_c01_legacy_render_and_switch_clean)
    await _run_case("C-02", _test_c02_stage_render_aspect_and_modulate)
    await _run_case("C-03", _test_c03_stage_missing_broken_and_warning_dedup)
    await _run_case("C-04", _test_c04_no_side_effects_on_state_or_view)
    await _run_case("C-05", _test_c05_clear_phases_and_rejected_reset)
    await _run_case("D-01", _test_d01_lab_stage_catalog_and_all_flows)
    await _run_case("D-02", _test_d02_lab_stage_checkpoint_roundtrip)
    await _run_case("D-03", _test_d03_input_guards_and_session_locks)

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
    var outcome := await _execute_case_callable(id, fn)
    _results.append({"id": id, "status": outcome.status, "detail": outcome.detail})


func _execute_case_callable(id: String, fn: Callable, record_failures: bool = true) -> Dictionary:
    var before_cnt := _failures.size()
    _case_completed = false
    await fn.call()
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


func _spawn_pres(size_vec: Vector2 = Vector2(960, 720)) -> Control:
    var host := Control.new()
    host.position = Vector2.ZERO
    host.size = size_vec
    root.add_child(host)
    var pres := PresScene.instantiate() as Control
    host.add_child(pres)
    return pres


func _cleanup_node(n: Node) -> void:
    if n != null and is_instance_valid(n):
        var p := n.get_parent()
        var target: Node = p if (p != null and p != root) else n
        if target.get_parent() != null:
            target.get_parent().remove_child(target)
        target.free()


func _test_c01_legacy_render_and_switch_clean() -> void:
    var pres := _spawn_pres(Vector2(1000, 760))
    var warnings: Array = []
    pres.portrait_warning.connect(func(path: String, reason: String): warnings.append({"path": path, "reason": reason}))

    # Legacy direct view with existing guide.png, missing portrait, and empty portrait
    var legacy_view := {
        "phase": "intro_pending",
        "instance_id": "inst_leg_1",
        "event_id": "EVT_LEG",
        "category": "travel",
        "intro_lines": [
            {"seq": 10, "speaker": "案内人", "text": "旧形式表示", "portrait": "res://ui/portraits/guide.png"},
            {"seq": 20, "speaker": "案内人", "text": "未存在フォールバック", "portrait": "res://ui/portraits/nonexistent.png"},
            {"seq": 30, "speaker": "", "text": "空portrait", "portrait": ""},
            {"seq": 40, "speaker": "案内人", "text": "SVG互換表示", "portrait": "res://icon.svg"},
            {"seq": 50, "speaker": "案内人", "text": "Texture2Dリソース互換", "portrait": "res://data/events/fixtures/ev1c1/art/test_gradient.tres"},
            {"seq": 60, "speaker": "案内人", "text": "非Texture2D資源拒否", "portrait": "res://scripts/events/event_util.gd"},
        ],
    }

    pres.present_view(legacy_view, 0)
    var s0: Dictionary = pres.get_rendered_snapshot()
    _assert(s0["visible"] and s0["portrait_visible"] and s0["portrait_has_texture"], "C-01: legacy guide.png should render")
    _assert(not s0["portrait_fallback_visible"] and not s0["stage"]["enabled"], "C-01: legacy mode must disable stage")

    pres.present_view(legacy_view, 1)
    var s1: Dictionary = pres.get_rendered_snapshot()
    _assert(not s1["portrait_visible"] and not s1["portrait_has_texture"] and s1["portrait_fallback_visible"], "C-01: legacy missing portrait fallback failed")
    _assert(warnings.size() == 1 and warnings[0]["path"] == "res://ui/portraits/nonexistent.png", "C-01: legacy portrait_warning failed")

    pres.present_view(legacy_view, 2)
    var s2: Dictionary = pres.get_rendered_snapshot()
    _assert(not s2["portrait_visible"] and not s2["portrait_fallback_visible"], "C-01: empty legacy portrait must hide frame/fallback")

    # Legacy 5-col SVG & .tres Texture2D resource compatibility (R1 #1)
    pres.present_view(legacy_view, 3)
    var s_svg: Dictionary = pres.get_rendered_snapshot()
    _assert(s_svg["portrait_visible"] and s_svg["portrait_has_texture"] and not s_svg["portrait_fallback_visible"], "C-01: legacy SVG res://icon.svg failed to render")
    _assert(warnings.size() == 1, "C-01: SVG should not emit portrait_warning")

    pres.present_view(legacy_view, 4)
    var s_tres: Dictionary = pres.get_rendered_snapshot()
    _assert(s_tres["portrait_visible"] and s_tres["portrait_has_texture"] and not s_tres["portrait_fallback_visible"], "C-01: legacy .tres Texture2D failed to render")
    _assert(warnings.size() == 1, "C-01: .tres Texture2D should not emit portrait_warning")

    pres.present_view(legacy_view, 5)
    var s_gd: Dictionary = pres.get_rendered_snapshot()
    _assert(not s_gd["portrait_visible"] and not s_gd["portrait_has_texture"] and s_gd["portrait_fallback_visible"], "C-01: non-Texture2D .gd should fallback cleanly")
    _assert(warnings.size() == 2 and warnings[1]["reason"] == "not_texture2d", "C-01: non-Texture2D .gd should emit not_texture2d warning")

    # Verify 5-column CSV catalog accepts SVG & .tres without narrowing rules
    var leg_raw := _minimal_event_raw("evt_intro", "evt_lbl", "evt_res")
    leg_raw["dialog_files"] = ["res://data/events/fixtures/dialogs/leg_extra.csv"]
    var leg_cat := Catalog.load_from_raw(
        leg_raw,
        {
            "res://data/events/fixtures/dialogs/leg_extra.csv": "id,seq,speaker,text,portrait\nevt_intro,10,案内人,SVG,res://icon.svg\nevt_intro,20,案内人,TRES,res://data/events/fixtures/ev1c1/art/test_gradient.tres\nevt_lbl,10,,進む,\nevt_res,10,案内人,完了,\n"
        }
    )
    _assert(leg_cat.ok, "C-01: 5-col catalog with SVG/.tres should succeed: %s" % str(leg_cat))
    _assert(leg_cat.catalog["dialogs"]["evt_intro"][0]["portrait"] == "res://icon.svg", "C-01: legacy SVG portrait string changed")
    _assert(leg_cat.catalog["dialogs"]["evt_intro"][1]["portrait"] == "res://data/events/fixtures/ev1c1/art/test_gradient.tres", "C-01: legacy .tres portrait string changed")

    # Legacy Runner -> Stage -> Legacy -> Stage switching must leave ZERO afterimage
    var stage_view := {
        "phase": "intro_pending",
        "instance_id": "inst_stg_1",
        "event_id": "EVT_STG",
        "category": "travel",
        "intro_lines": [
            {
                "seq": 10, "speaker": "マルク", "text": "新形式", "portrait": "",
                "stage": {
                    "left": "res://data/events/fixtures/ev1c1/art/chara_left_merchant.png",
                    "right": "res://data/events/fixtures/ev1c1/art/chara_right_escort.png",
                    "background": "res://data/events/fixtures/ev1c1/art/bg_highway_day.png",
                    "active_side": "left",
                },
            }
        ],
    }

    pres.present_view(stage_view, 0)
    var st_snap: Dictionary = pres.get_rendered_snapshot()
    _assert(st_snap["stage"]["enabled"] and st_snap["stage"]["background"]["has_texture"], "C-01: stage switch failed")
    _assert(not st_snap["portrait_visible"] and not st_snap["portrait_has_texture"], "C-01: legacy portrait leaked into stage")

    # Switch back to legacy line 0
    pres.present_view(legacy_view, 0)
    var back_leg: Dictionary = pres.get_rendered_snapshot()
    _assert(not back_leg["stage"]["enabled"], "C-01: stage remained enabled on legacy view")
    _assert(not back_leg["stage"]["background"]["visible"] and not back_leg["stage"]["background"]["has_texture"], "C-01: stage bg leaked into legacy")
    _assert(not back_leg["stage"]["left"]["visible"] and not back_leg["stage"]["left"]["has_texture"], "C-01: stage left leaked into legacy")
    _assert(not back_leg["stage"]["right"]["visible"] and not back_leg["stage"]["right"]["has_texture"], "C-01: stage right leaked into legacy")
    _assert(back_leg["portrait_visible"] and back_leg["portrait_has_texture"], "C-01: legacy guide.png failed after stage")

    # Switch back to stage again
    pres.present_view(stage_view, 0)
    var st_again: Dictionary = pres.get_rendered_snapshot()
    _assert(st_again["stage"]["enabled"] and not st_again["portrait_visible"] and not st_again["portrait_has_texture"], "C-01: legacy portrait leaked on re-enter stage")

    _cleanup_node(pres)
    _mark_done()


func _test_c02_stage_render_aspect_and_modulate() -> void:
    var pres := _spawn_pres(Vector2(1180, 960))
    var left_img := "res://data/events/fixtures/ev1c1/art/chara_left_merchant.png"
    var right_img := "res://data/events/fixtures/ev1c1/art/chara_right_escort.png"
    var bg1 := "res://data/events/fixtures/ev1c1/art/bg_highway_day.png"
    var bg2 := "res://data/events/fixtures/ev1c1/art/bg_town_dusk.png"

    var view := {
        "phase": "intro_pending",
        "instance_id": "inst_c02",
        "event_id": "EVT_C02",
        "category": "travel",
        "intro_lines": [
            {"seq": 10, "speaker": "マルク", "text": "左発言", "portrait": "", "stage": {"left": left_img, "right": right_img, "background": bg1, "active_side": "left"}},
            {"seq": 20, "speaker": "護衛", "text": "右発言", "portrait": "", "stage": {"left": left_img, "right": right_img, "background": bg1, "active_side": "right"}},
            {"seq": 30, "speaker": "", "text": "地の文", "portrait": "", "stage": {"left": left_img, "right": right_img, "background": bg1, "active_side": "none"}},
            {"seq": 40, "speaker": "マルク", "text": "右退場・背景差替", "portrait": "", "stage": {"left": left_img, "right": "", "background": bg2, "active_side": "left"}},
            {"seq": 50, "speaker": "", "text": "背景消去・両なし", "portrait": "", "stage": {"left": "", "right": "", "background": "", "active_side": "none"}},
        ],
    }

    var active_col := Color(1.0, 1.0, 1.0, 1.0)
    var dim_col := Color(0.60, 0.60, 0.60, 1.0)

    # Line 0: active_side = left -> left bright, right dimmed, background shown, legacy portrait hidden
    pres.present_view(view, 0)
    await process_frame
    await process_frame
    var s0: Dictionary = pres.get_rendered_snapshot()
    _assert(s0["stage"]["enabled"] and s0["stage"]["active_side"] == "left", "C-02: line 0 stage active_side failed")
    _assert(s0["stage"]["background"]["visible"] and s0["stage"]["background"]["has_texture"] and s0["stage"]["background"]["path"] == bg1, "C-02: line 0 bg failed")
    _assert(s0["stage"]["left"]["visible"] and s0["stage"]["left"]["has_texture"] and s0["stage"]["right"]["visible"] and s0["stage"]["right"]["has_texture"], "C-02: both portraits must render")
    _assert(s0["stage"]["left"]["modulate"] == active_col and s0["stage"]["right"]["modulate"] == dim_col, "C-02: line 0 modulate mismatch")
    _assert(not s0["portrait_visible"] and not s0["portrait_has_texture"], "C-02: legacy portrait must not double-draw")

    # Verify aspect ratio preservation, non-upscale, bottom alignment, and non-overlapping left/right positions on real nodes
    var left_node: TextureRect = pres.find_child("LeftPortrait", true, false)
    var right_node: TextureRect = pres.find_child("RightPortrait", true, false)
    var left_slot: Control = pres.find_child("LeftSlot", true, false)
    var right_slot: Control = pres.find_child("RightSlot", true, false)
    var tex_sz: Vector2 = left_node.texture.get_size()
    var expected_ratio: float = tex_sz.x / tex_sz.y
    var actual_ratio: float = left_node.size.x / left_node.size.y
    _assert(absf(expected_ratio - actual_ratio) < 0.02, "C-02: left portrait aspect distorted (%f vs %f)" % [expected_ratio, actual_ratio])
    _assert(left_node.size.x <= tex_sz.x + 0.5 and left_node.size.y <= tex_sz.y + 0.5, "C-02: portrait upscaled beyond source size")
    _assert(absf((left_node.position.y + left_node.size.y) - left_slot.size.y) < 1.0, "C-02: left portrait not bottom-aligned")
    _assert(absf((right_node.position.y + right_node.size.y) - right_slot.size.y) < 1.0, "C-02: right portrait not bottom-aligned")
    _assert(left_slot.global_position.x + left_slot.size.x <= right_slot.global_position.x + 1.0, "C-02: left and right slots overlap")

    # Line 1: active_side = right -> left dimmed, right bright
    pres.present_view(view, 1)
    var s1: Dictionary = pres.get_rendered_snapshot()
    _assert(s1["stage"]["left"]["modulate"] == dim_col and s1["stage"]["right"]["modulate"] == active_col, "C-02: line 1 modulate mismatch")

    # Line 2: active_side = none, empty speaker -> both bright, speaker cleared
    pres.present_view(view, 2)
    var s2: Dictionary = pres.get_rendered_snapshot()
    _assert(s2["speaker"] == "" and s2["stage"]["active_side"] == "none", "C-02: line 2 speaker/active_side mismatch")
    _assert(s2["stage"]["left"]["modulate"] == active_col and s2["stage"]["right"]["modulate"] == active_col, "C-02: line 2 none modulate mismatch")

    # Line 3: right cleared (transparent empty slot, no fallback), bg replaced, left active
    pres.present_view(view, 3)
    var s3: Dictionary = pres.get_rendered_snapshot()
    _assert(s3["stage"]["left"]["visible"] and s3["stage"]["left"]["has_texture"], "C-02: line 3 left missing")
    _assert(not s3["stage"]["right"]["visible"] and not s3["stage"]["right"]["has_texture"] and not s3["stage"]["right"]["fallback_visible"], "C-02: line 3 empty right must stay transparent without fallback")
    _assert(s3["stage"]["background"]["path"] == bg2 and s3["stage"]["background"]["has_texture"], "C-02: line 3 bg replace failed")

    # Line 4: all cleared -> no images, no fallback
    pres.present_view(view, 4)
    var s4: Dictionary = pres.get_rendered_snapshot()
    _assert(not s4["stage"]["background"]["visible"] and not s4["stage"]["background"]["fallback"], "C-02: line 4 cleared bg mismatch")
    _assert(not s4["stage"]["left"]["visible"] and not s4["stage"]["left"]["fallback_visible"], "C-02: line 4 cleared left mismatch")
    _assert(not s4["stage"]["right"]["visible"] and not s4["stage"]["right"]["fallback_visible"], "C-02: line 4 cleared right mismatch")

    _cleanup_node(pres)
    _mark_done()


func _test_c03_stage_missing_broken_and_warning_dedup() -> void:
    var pres := _spawn_pres(Vector2(1000, 720))
    var warnings: Array = []
    pres.stage_image_warning.connect(func(slot: String, path: String, reason: String):
        warnings.append({"slot": slot, "path": path, "reason": reason})
    )

    var ok_left := "res://data/events/fixtures/ev1c1/art/chara_left_merchant.png"
    var ok_bg := "res://data/events/fixtures/ev1c1/art/bg_highway_day.png"
    var broken_png := "res://data/events/fixtures/ev1c1/art/broken_fake_image.png"
    var missing_left := "res://data/events/fixtures/ev1c1/art/missing_left.png"
    var missing_bg := "res://data/events/fixtures/ev1c1/art/missing_bg.png"

    var view := {
        "phase": "intro_pending",
        "instance_id": "inst_c03",
        "event_id": "EVT_C03",
        "category": "travel",
        "intro_lines": [
            {"seq": 10, "speaker": "商人", "text": "正常表示", "portrait": "", "stage": {"left": ok_left, "right": "", "background": ok_bg, "active_side": "left"}},
            {"seq": 20, "speaker": "護衛", "text": "全スロット失敗", "portrait": "", "stage": {"left": missing_left, "right": broken_png, "background": missing_bg, "active_side": "right"}},
            {"seq": 30, "speaker": "", "text": "空スロット正常化", "portrait": "", "stage": {"left": "", "right": "", "background": "", "active_side": "none"}},
            {"seq": 40, "speaker": "危険", "text": "不正拡張子直接入力防御", "portrait": "", "stage": {"left": "http://bad.example/x.png", "right": "res://scripts/events/event_runner.gd", "background": "", "active_side": "none"}},
        ],
    }

    # Line 0: Valid load -> 0 warnings
    pres.present_view(view, 0)
    _assert(warnings.is_empty(), "C-03: valid images should emit 0 warnings")

    # Line 1: Missing left + broken right + missing bg -> previous textures MUST be cleared, fallbacks shown, 3 distinct slot warnings emitted
    pres.present_view(view, 1)
    var s1: Dictionary = pres.get_rendered_snapshot()
    _assert(not s1["stage"]["left"]["visible"] and not s1["stage"]["left"]["has_texture"] and s1["stage"]["left"]["fallback_visible"], "C-03: left fallback expected")
    _assert(not s1["stage"]["right"]["visible"] and not s1["stage"]["right"]["has_texture"] and s1["stage"]["right"]["fallback_visible"], "C-03: broken right fallback expected")
    _assert(not s1["stage"]["background"]["visible"] and not s1["stage"]["background"]["has_texture"] and s1["stage"]["background"]["fallback"], "C-03: missing bg must revert to base with fallback flag")
    _assert(s1["speaker"] == "護衛" and s1["body"] == "全スロット失敗", "C-03: dialogue text must stay intact when images fail")
    _assert(warnings.size() == 3, "C-03: expected 3 warnings (bg/left/right), got %d (%s)" % [warnings.size(), str(warnings)])

    # Verify each slot warning carries distinct slot & reason
    var warned_slots := {}
    for w in warnings:
        warned_slots[String(w["slot"])] = w
    _assert(warned_slots.has("background") and warned_slots["background"]["reason"] == "resource_not_found", "C-03: missing bg warning mismatch")
    _assert(warned_slots.has("left") and warned_slots["left"]["reason"] == "resource_not_found", "C-03: missing left warning mismatch")
    _assert(warned_slots.has("right") and warned_slots["right"]["reason"] == "not_texture2d", "C-03: broken right warning mismatch")

    # Re-rendering identical state and resizing must NOT spam warnings
    pres.present_view(view, 1)
    pres._layout_stage_portraits()
    var left_slot: Control = pres.find_child("LeftSlot", true, false) as Control
    var right_slot: Control = pres.find_child("RightSlot", true, false) as Control
    var left_fb: Control = pres.find_child("LeftFallback", true, false) as Control
    var right_fb: Control = pres.find_child("RightFallback", true, false) as Control
    _assert(left_slot != null and right_slot != null and left_fb != null and right_fb != null, "C-03: stage fallback/slot nodes missing")
    _assert(left_fb.visible and right_fb.visible, "C-03: both fallback panels should be visible")
    _assert(left_fb.size.y >= 64.0 and left_fb.size.y <= 150.0, "C-03: left fallback height should be compact (got %s)" % str(left_fb.size))
    _assert(right_fb.size.y >= 64.0 and right_fb.size.y <= 150.0, "C-03: right fallback height should be compact (got %s)" % str(right_fb.size))
    _assert(abs(left_fb.size.x - right_fb.size.x) <= 1.0 and abs(left_fb.size.y - right_fb.size.y) <= 1.0, "C-03: left/right fallback sizes must match (L=%s R=%s)" % [str(left_fb.size), str(right_fb.size)])
    _assert(abs(left_fb.global_position.y - right_fb.global_position.y) <= 1.0, "C-03: left/right fallback Y must align (Ly=%s Ry=%s)" % [str(left_fb.global_position.y), str(right_fb.global_position.y)])
    _assert(left_slot.get_global_rect().encloses(left_fb.get_global_rect()), "C-03: left fallback escaped LeftSlot (%s vs %s)" % [str(left_fb.get_global_rect()), str(left_slot.get_global_rect())])
    _assert(right_slot.get_global_rect().encloses(right_fb.get_global_rect()), "C-03: right fallback escaped RightSlot (%s vs %s)" % [str(right_fb.get_global_rect()), str(right_slot.get_global_rect())])
    _assert(left_fb.get_global_rect().end.x < right_fb.get_global_rect().position.x, "C-03: left/right fallback boxes overlapped")
    var left_lbl := left_fb.get_child(0) as Label
    var right_lbl := right_fb.get_child(0) as Label
    _assert(left_lbl.size.y <= left_fb.size.y and right_lbl.size.y <= right_fb.size.y, "C-03: fallback label overflowed box")

    (pres.get_parent() as Control).size = Vector2(1200, 800)
    pres._layout_stage_portraits()
    _assert(abs(left_fb.global_position.y - right_fb.global_position.y) <= 1.0, "C-03: post-resize fallback Y misaligned")
    _assert(abs(left_fb.size.y - right_fb.size.y) <= 1.0, "C-03: post-resize fallback height misaligned")
    _assert(left_slot.get_global_rect().encloses(left_fb.get_global_rect()), "C-03: post-resize left fallback escaped LeftSlot")
    _assert(right_slot.get_global_rect().encloses(right_fb.get_global_rect()), "C-03: post-resize right fallback escaped RightSlot")
    _assert(warnings.size() == 3, "C-03: repeated render/resize must not spam stage warnings")

    # Line 2: Clear to empty -> no fallbacks
    pres.present_view(view, 2)
    var s2: Dictionary = pres.get_rendered_snapshot()
    _assert(not s2["stage"]["left"]["fallback_visible"] and not s2["stage"]["right"]["fallback_visible"] and not s2["stage"]["background"]["fallback"], "C-03: empty slots must clear fallbacks")

    # Line 3: Direct unsafe URL/non-image script path -> blocked by path guard without loading script
    var before_w := warnings.size()
    pres.present_view(view, 3)
    var s3: Dictionary = pres.get_rendered_snapshot()
    _assert(s3["stage"]["left"]["fallback_visible"] and s3["stage"]["right"]["fallback_visible"], "C-03: unsafe paths must fallback cleanly")
    _assert(warnings.size() == before_w + 2, "C-03: unsafe paths should warn twice (left & right)")

    _cleanup_node(pres)
    _mark_done()


func _test_c04_no_side_effects_on_state_or_view() -> void:
    var p := "res://data/events/fixtures/dialogs/stage_c04.csv"
    var raw := _minimal_event_raw()
    raw["dialog_files"] = [p]
    var h9 := "id,seq,speaker,text,portrait,portrait_left,portrait_right,active_side,background\n"
    var csv_txt := h9
    csv_txt += "evt_intro,10,マルク,1行目,,res://data/events/fixtures/ev1c1/art/chara_left_merchant.png,,left,res://data/events/fixtures/ev1c1/art/bg_highway_day.png\n"
    csv_txt += "evt_intro,20,護衛,2行目,,,res://data/events/fixtures/ev1c1/art/chara_right_escort.png,right,\n"
    csv_txt += "evt_lbl1,10,,進む,,,,,\n"
    csv_txt += "evt_res1,10,,確定結果,,CLEAR,CLEAR,none,CLEAR\n"

    var cat_r := Catalog.load_from_raw(raw, {p: csv_txt}, "mem_c04")
    _assert(cat_r.ok, "C-04: catalog load failed")

    var runner := Runner.new()
    var mock := MockAdapter.new()
    _assert(runner.setup(cat_r.catalog, 11111, 22222).ok, "C-04: runner setup failed")
    _assert(runner.begin("trig_c04", "travel", {"day": 10, "scope_id": "r1"}, 0, null).ok, "C-04: begin failed")

    var snap_runner_0: Dictionary = U.deep_copy(runner.export_state())
    var snap_mock_0: Dictionary = U.deep_copy(mock.export_state())
    var snap_rng_0: Dictionary = U.deep_copy(runner.get_debug_state()["rng"])

    var pres := _spawn_pres(Vector2(1000, 720))
    var gv := runner.get_view()
    _assert(gv.ok, "C-04: get_view failed")
    var view_copy: Dictionary = U.deep_copy(gv.view)

    # Ensure unconfirmed result text/image/effects do NOT appear in intro or choice phases
    pres.present_view(gv.view, 0)
    var vs0: Dictionary = pres.get_rendered_snapshot()
    _assert(not vs0["effects_visible"] and vs0["body"].find("確定結果") == -1, "C-04: result leaked during intro")
    pres.present_view(gv.view, 1)
    pres.present_view(gv.view, 0) # backward re-render
    (pres.get_parent() as Control).size = Vector2(700, 500)
    pres._layout_stage_portraits()
    pres.clear_presentation()

    _assert(U.deep_equal(gv.view, view_copy), "C-04: present_view mutated input view dictionary")
    _assert(U.deep_equal(runner.export_state(), snap_runner_0), "C-04: rendering mutated Runner state")
    _assert(U.deep_equal(mock.export_state(), snap_mock_0), "C-04: rendering mutated Mock state")
    _assert(U.deep_equal(runner.get_debug_state()["rng"], snap_rng_0), "C-04: rendering mutated RNG")

    # Confirm intro -> choice_pending must still hide result and effects
    _assert(runner.confirm_intro().ok, "C-04: confirm_intro failed")
    var gvc := runner.get_view()
    pres.present_view(gvc.view, 0)
    var vsc: Dictionary = pres.get_rendered_snapshot()
    _assert(vsc["phase"] == "choice_pending" and not vsc["effects_visible"] and vsc["body"].find("確定結果") == -1, "C-04: result/effects leaked during choice_pending")

    _cleanup_node(pres)
    _mark_done()


func _test_c05_clear_phases_and_rejected_reset() -> void:
    var pres := _spawn_pres(Vector2(1000, 720))
    var stage_view := {
        "phase": "intro_pending",
        "instance_id": "inst_c05",
        "event_id": "EVT_C05",
        "category": "travel",
        "intro_lines": [
            {
                "seq": 10, "speaker": "商人", "text": "表示中", "portrait": "",
                "stage": {
                    "left": "res://data/events/fixtures/ev1c1/art/chara_left_merchant.png",
                    "right": "res://data/events/fixtures/ev1c1/art/missing_right.png",
                    "background": "res://data/events/fixtures/ev1c1/art/bg_highway_day.png",
                    "active_side": "right",
                },
            }
        ],
    }

    var assert_stage_reset := func(label: String) -> void:
        var s: Dictionary = pres.get_rendered_snapshot()
        _assert(not s["stage"]["enabled"], "C-05: %s did not reset stage.enabled" % label)
        _assert(not s["stage"]["background"]["visible"] and not s["stage"]["background"]["has_texture"] and not s["stage"]["background"]["fallback"], "C-05: %s did not reset bg" % label)
        _assert(not s["stage"]["left"]["visible"] and not s["stage"]["left"]["has_texture"] and not s["stage"]["left"]["fallback_visible"], "C-05: %s did not reset left" % label)
        _assert(not s["stage"]["right"]["visible"] and not s["stage"]["right"]["has_texture"] and not s["stage"]["right"]["fallback_visible"], "C-05: %s did not reset right" % label)
        _assert(not s["portrait_visible"] and not s["portrait_has_texture"] and not s["portrait_fallback_visible"], "C-05: %s did not reset legacy portrait" % label)

    pres.present_view(stage_view, 0)
    pres.clear_presentation()
    _assert(not pres.visible, "C-05: clear_presentation should hide control")
    assert_stage_reset.call("clear_presentation")

    for ph in ["idle", "completed", "effect_pending", "unknown_phase_xyz"]:
        pres.present_view(stage_view, 0)
        pres.present_view({"phase": ph}, 0)
        _assert(not pres.visible, "C-05: phase %s should hide control" % ph)
        assert_stage_reset.call("phase_%s" % ph)

    # Empty intro_lines -> visible window with cleared stage/portraits
    pres.present_view(stage_view, 0)
    pres.present_view({"phase": "intro_pending", "intro_lines": []}, 0)
    _assert(pres.visible, "C-05: empty intro_lines stays visible for fallback action")
    assert_stage_reset.call("empty_intro_lines")

    # Rejected result -> must clear all stage visuals, display rejected body + "適用なし", action button enabled
    pres.present_view(stage_view, 0)
    var ack_fired := {"cnt": 0}
    pres.result_ack_requested.connect(func(): ack_fired["cnt"] += 1)
    pres.present_view({
        "phase": "result_pending",
        "instance_id": "inst_c05",
        "effect_status": "rejected",
        "reason": "mock_rejected",
        "result_lines": [{"seq": 10, "speaker": "不正", "text": "出てはいけない成功文", "portrait": "", "stage": stage_view["intro_lines"][0]["stage"]}],
    }, 0)
    var rej_snap: Dictionary = pres.get_rendered_snapshot()
    assert_stage_reset.call("rejected_result")
    _assert(rej_snap["body"].find("効果を適用できませんでした") >= 0 and rej_snap["body"].find("出てはいけない成功文") == -1, "C-05: rejected view showed wrong body")
    _assert(rej_snap["effects_texts"] == ["・適用なし"], "C-05: rejected effects mismatch: %s" % str(rej_snap["effects_texts"]))
    _assert(rej_snap["action_visible"] and not rej_snap["action_disabled"], "C-05: rejected close button should be active")
    pres.trigger_primary_action()
    _assert(ack_fired["cnt"] == 1, "C-05: rejected close button did not fire result_ack_requested")

    _cleanup_node(pres)
    _mark_done()


func _spawn_lab(size_vec: Vector2 = Vector2(1280, 720)) -> Control:
    var host := Control.new()
    host.position = Vector2.ZERO
    host.size = size_vec
    root.add_child(host)
    var lab := LabScene.instantiate() as Control
    host.add_child(lab)
    return lab


func _test_d01_lab_stage_catalog_and_all_flows() -> void:
    var lab := _spawn_lab(Vector2(1280, 720))
    await process_frame
    var ctrl: Object = lab.get_controller()
    var pres: Control = lab.get_presentation()
    var cat_opt: OptionButton = lab.find_child("CatalogPresetOption", true, false)
    var cat_edit: LineEdit = lab.find_child("CatalogPathEdit", true, false)
    var init_btn: Button = lab.find_child("InitSessionButton", true, false)
    var force_opt: OptionButton = lab.find_child("ForceEventOption", true, false)
    var force_btn: Button = lab.find_child("ForceButton", true, false)
    var mock_chk: CheckBox = lab.find_child("MockRejectCheck", true, false)
    var preset_fest_off: Button = lab.find_child("Preset_festival_off", true, false)
    var preset_fest_on: Button = lab.find_child("Preset_festival_on", true, false)
    var draw_btn: Button = lab.find_child("DrawButton", true, false)

    # 1. Existing 2 presets + new EV-1c-1 preset switching + default preserved
    _assert(cat_opt.item_count == 3, "D-01: expected 3 catalog presets")
    _assert(cat_edit.text == ControllerScript.DEFAULT_CATALOG_PATH, "D-01: default catalog must stay ev1a_events.json")
    cat_opt.selected = 1
    cat_opt.item_selected.emit(1)
    _assert(cat_edit.text == ControllerScript.SHOWCASE_CATALOG_PATH, "D-01: preset 1 path mismatch")
    cat_opt.selected = 2
    cat_opt.item_selected.emit(2)
    _assert(cat_edit.text == ControllerScript.STAGE_CATALOG_PATH, "D-01: preset 2 path mismatch")
    init_btn.pressed.emit()
    await process_frame
    _assert(ctrl.is_catalog_loaded() and ctrl.get_catalog_path() == ControllerScript.STAGE_CATALOG_PATH, "D-01: stage catalog init failed")

    # Helper to select event in ForceEventOption by ID
    var select_force_id := func(eid: String) -> void:
        for i in force_opt.item_count:
            if String(force_opt.get_item_metadata(i)) == eid:
                force_opt.selected = i
                return
        _assert(false, "D-01: missing event id %s in ForceEventOption" % eid)

    # 2. EVT_EV1C1_STAGE_SHOWCASE: 6 intro lines -> choice (inherits last intro stage) -> 7 effects result (2 lines) -> completed
    select_force_id.call("EVT_EV1C1_STAGE_SHOWCASE")
    force_btn.pressed.emit()
    _assert(ctrl.get_phase() == "intro_pending", "D-01: showcase intro failed")
    var snap0: Dictionary = pres.get_rendered_snapshot()
    _assert(snap0["speaker"] == "商人マルク" and snap0["stage"]["background"]["path"].ends_with("bg_highway_day.png"), "D-01: seq 10 stage mismatch")
    _assert(snap0["stage"]["active_side"] == "left" and snap0["stage"]["right"]["modulate"] == Color(0.60, 0.60, 0.60, 1.0), "D-01: seq 10 modulate mismatch")

    # Advance through all 6 lines (seq 10->20->30->40->50->60)
    for step_idx in 5:
        pres.trigger_primary_action()
    var snap_last_intro: Dictionary = pres.get_rendered_snapshot()
    _assert(ctrl.get_cursor_line() == 5 and snap_last_intro["speaker"] == "護衛" and snap_last_intro["stage"]["active_side"] == "right", "D-01: seq 60 stage mismatch")

    # Confirm intro -> choice_pending retains last intro line's stage visuals
    pres.trigger_primary_action()
    var snap_ch: Dictionary = pres.get_rendered_snapshot()
    _assert(snap_ch["phase"] == "choice_pending" and snap_ch["choices_texts"].size() == 2, "D-01: choice phase failed")
    _assert(snap_ch["stage"]["left"]["has_texture"] and snap_ch["stage"]["right"]["has_texture"] and snap_ch["stage"]["active_side"] == "right", "D-01: choice must retain last intro stage")
    _assert(snap_ch["stage"]["background"]["path"].ends_with("bg_town_dusk.png"), "D-01: choice must retain bg_town_dusk.png")

    # Select choice 0 -> result_pending seq 10 (independent result_id: left only + dusk bg) -> seq 20 (CLEAR bg + 7 effects) -> completed
    pres.trigger_choice_by_index(0)
    var snap_r0: Dictionary = pres.get_rendered_snapshot()
    _assert(snap_r0["phase"] == "result_pending" and not snap_r0["effects_visible"], "D-01: result line 0 should hide effects until last line")
    _assert(snap_r0["stage"]["left"]["has_texture"] and not snap_r0["stage"]["right"]["visible"] and snap_r0["stage"]["background"]["has_texture"], "D-01: result line 0 stage mismatch")
    pres.trigger_primary_action()
    var snap_r1: Dictionary = pres.get_rendered_snapshot()
    _assert(snap_r1["effects_visible"] and snap_r1["effects_texts"].size() == 7, "D-01: expected 7 formatted effects on result final line")
    _assert(not snap_r1["stage"]["background"]["visible"], "D-01: result line 1 CLEAR bg mismatch")
    pres.trigger_primary_action()
    _assert(ctrl.get_phase() == "completed" and not pres.visible, "D-01: showcase did not complete cleanly")

    # 3. EVT_EV1C1_STAGE_SOLO_MISSING: missing/broken stage assets log STAGE WARN without halting + no-choice auto_outcomes
    select_force_id.call("EVT_EV1C1_STAGE_SOLO_MISSING")
    force_btn.pressed.emit()
    pres.trigger_primary_action() # line 2 (missing/broken)
    var snap_miss: Dictionary = pres.get_rendered_snapshot()
    _assert(snap_miss["stage"]["left"]["fallback_visible"] and snap_miss["stage"]["right"]["fallback_visible"] and snap_miss["stage"]["background"]["fallback"], "D-01: missing/broken fallbacks failed")
    var logs_joined := "\n".join(ctrl.get_logs())
    _assert(logs_joined.find("STAGE WARN [left]:") >= 0 and logs_joined.find("STAGE WARN [right]:") >= 0 and logs_joined.find("STAGE WARN [background]:") >= 0, "D-01: missing STAGE WARN logs in controller")
    pres.trigger_primary_action() # line 3 (CLEAR)
    pres.trigger_primary_action() # confirm -> auto_outcome result
    _assert(ctrl.get_phase() == "result_pending", "D-01: no-choice auto_outcome failed")
    pres.trigger_primary_action()
    _assert(ctrl.get_phase() == "completed", "D-01: missing scenario did not finish")

    # 4. EVT_EV1C1_RESULT_ONLY_STAGE: intro_dialog_id == null -> immediate result -> CLEAR
    select_force_id.call("EVT_EV1C1_RESULT_ONLY_STAGE")
    force_btn.pressed.emit()
    var snap_ro0: Dictionary = pres.get_rendered_snapshot()
    _assert(snap_ro0["phase"] == "result_pending" and snap_ro0["stage"]["right"]["has_texture"] and snap_ro0["stage"]["background"]["has_texture"], "D-01: result-only line 0 failed")
    pres.trigger_primary_action()
    var snap_ro1: Dictionary = pres.get_rendered_snapshot()
    _assert(not snap_ro1["stage"]["right"]["visible"] and not snap_ro1["stage"]["background"]["visible"], "D-01: result-only CLEAR failed")
    pres.trigger_primary_action()
    _assert(ctrl.get_phase() == "completed", "D-01: result-only did not complete")

    # 5. Legacy 5-col inside same catalog + NONE personal draw + Mock reject clearing stage
    preset_fest_off.pressed.emit()
    draw_btn.pressed.emit()
    _assert(ctrl.get_phase() == "completed" and String(ctrl.get_current_view().get("outcome", "")) == "none", "D-01: expected NONE draw with festival_off")

    preset_fest_on.pressed.emit()
    select_force_id.call("EVT_EV1C1_LEGACY_FIVE_COL")
    force_btn.pressed.emit()
    var snap_leg: Dictionary = pres.get_rendered_snapshot()
    _assert(not snap_leg["stage"]["enabled"] and snap_leg["portrait_visible"] and snap_leg["portrait_has_texture"], "D-01: legacy event inside stage catalog failed")
    pres.trigger_primary_action()
    pres.trigger_primary_action() # choice
    pres.trigger_choice_by_index(0)
    pres.trigger_primary_action()

    # 6. Mock reject clears stage and preserves close action
    var preset_escort_on: Button = lab.find_child("Preset_escort_on", true, false)
    preset_escort_on.pressed.emit()
    mock_chk.button_pressed = true
    select_force_id.call("EVT_EV1C1_STAGE_SHOWCASE")
    force_btn.pressed.emit()
    for step_idx in 6:
        pres.trigger_primary_action()
    pres.trigger_choice_by_index(0)
    var snap_rej: Dictionary = pres.get_rendered_snapshot()
    _assert(snap_rej["phase"] == "result_pending" and not snap_rej["stage"]["enabled"] and snap_rej["effects_texts"] == ["・適用なし"], "D-01: rejected mock must clear stage")
    pres.trigger_primary_action()
    _assert(ctrl.get_phase() == "completed", "D-01: rejected event did not close cleanly")

    _cleanup_node(lab)
    _mark_done()


func _test_d02_lab_stage_checkpoint_roundtrip() -> void:
    var lab := _spawn_lab(Vector2(1920, 1080))
    await process_frame
    var ctrl: Object = lab.get_controller()
    var pres: Control = lab.get_presentation()
    var cp_save_btn: Button = lab.find_child("CheckpointSaveButton", true, false)
    var cp_restore_btn: Button = lab.find_child("CheckpointRestoreButton", true, false)

    _assert(ctrl.initialize_session(ControllerScript.STAGE_CATALOG_PATH, "24680", "13579").ok, "D-02: init stage catalog failed")

    # Save checkpoints across idle, intro mid-line (with CLEAR/bg replace), choice_pending, result mid-line, result final-line (CLEAR), and completed
    cp_save_btn.pressed.emit()
    var cp_idle: Dictionary = U.deep_copy(ctrl._checkpoint)

    _assert(ctrl.trigger_forced("EVT_EV1C1_STAGE_SHOWCASE").ok, "D-02: trigger showcase failed")
    # Advance to line 3 (seq 40: right CLEAR, left guide.png, bg town dusk, active_side=left)
    ctrl.advance_or_confirm_intro()
    ctrl.advance_or_confirm_intro()
    ctrl.advance_or_confirm_intro()
    var snap_intro_l3: Dictionary = pres.get_rendered_snapshot()
    cp_save_btn.pressed.emit()
    var cp_intro_l3: Dictionary = U.deep_copy(ctrl._checkpoint)

    # Advance to choice_pending and save
    ctrl.advance_or_confirm_intro()
    ctrl.advance_or_confirm_intro()
    ctrl.advance_or_confirm_intro()
    var snap_choice: Dictionary = pres.get_rendered_snapshot()
    cp_save_btn.pressed.emit()
    var cp_choice: Dictionary = U.deep_copy(ctrl._checkpoint)

    # Select choice 0 -> result line 0 and save
    ctrl.select_choice("ch_full_effects")
    var snap_res0: Dictionary = pres.get_rendered_snapshot()
    var diag_res0: Dictionary = U.deep_copy(ctrl.get_spoiler_diagnostics())
    cp_save_btn.pressed.emit()
    var cp_res0: Dictionary = U.deep_copy(ctrl._checkpoint)

    # Advance to result line 1 (bg CLEAR + 7 effects) and save
    ctrl.advance_or_ack_result()
    var snap_res1: Dictionary = pres.get_rendered_snapshot()
    var diag_res1: Dictionary = U.deep_copy(ctrl.get_spoiler_diagnostics())
    cp_save_btn.pressed.emit()
    var cp_res1: Dictionary = U.deep_copy(ctrl._checkpoint)

    # Ack -> completed and save
    ctrl.advance_or_ack_result()
    cp_save_btn.pressed.emit()
    var cp_completed: Dictionary = U.deep_copy(ctrl._checkpoint)

    # Now run a different event & seed session on a fresh controller, then restore each checkpoint via real restore path!
    var ctrl2: Object = ControllerScript.new()
    _assert(ctrl2.initialize_session(ControllerScript.STAGE_CATALOG_PATH, "24680", "13579").ok, "D-02: ctrl2 init failed")
    _assert(ctrl2.trigger_forced("EVT_EV1C1_RESULT_ONLY_STAGE").ok, "D-02: ctrl2 diversion failed")
    var pres2 := _spawn_pres(Vector2(1920, 1080))
    await process_frame
    var sync_pres2 := func() -> Dictionary:
        pres2.present_view(ctrl2.get_current_view(), ctrl2.get_cursor_line())
        return pres2.get_rendered_snapshot()
    sync_pres2.call()

    # Restore intro line 3 -> full snapshot equality!
    _assert(ctrl2.restore_checkpoint(cp_intro_l3).ok, "D-02: restore cp_intro_l3 failed")
    var rest_i3: Dictionary = sync_pres2.call()
    _assert(U.deep_equal(rest_i3, snap_intro_l3), "D-02: restored intro_l3 snapshot mismatch")

    # Restore result line 0 -> mock applied count/ledger identical (no re-apply!)
    _assert(ctrl2.restore_checkpoint(cp_res0).ok, "D-02: restore cp_res0 failed")
    var rest_r0: Dictionary = sync_pres2.call()
    _assert(U.deep_equal(rest_r0, snap_res0), "D-02: restored res0 snapshot mismatch")
    _assert(U.deep_equal(ctrl2.get_spoiler_diagnostics()["mock_state"], diag_res0["mock_state"]), "D-02: result restore mutated mock ledger")

    # Restore result line 1 (bg CLEAR + 7 effects) -> exact match & applied_count unchanged
    _assert(ctrl2.restore_checkpoint(cp_res1).ok, "D-02: restore cp_res1 failed")
    var rest_r1: Dictionary = sync_pres2.call()
    _assert(U.deep_equal(rest_r1, snap_res1), "D-02: restored res1 snapshot mismatch")
    _assert(ctrl2.get_applied_count() == int(diag_res1["mock_state"]["applied_count"]), "D-02: applied_count changed on res1 restore")

    # Restore idle / completed cleanly
    _assert(ctrl2.restore_checkpoint(cp_idle).ok and ctrl2.get_phase() == "idle", "D-02: restore idle failed")
    _assert(ctrl2.restore_checkpoint(cp_completed).ok and ctrl2.get_phase() == "completed", "D-02: restore completed failed")

    # Restore choice_pending and choose ch_full_effects -> exact same result & applied effects as original seed!
    _assert(ctrl2.restore_checkpoint(cp_choice).ok, "D-02: restore cp_choice failed")
    _assert(U.deep_equal(sync_pres2.call(), snap_choice), "D-02: restored choice snapshot mismatch")
    _assert(ctrl2.select_choice("ch_full_effects").ok, "D-02: select after restore failed")
    _assert(U.deep_equal(sync_pres2.call(), snap_res0), "D-02: re-selected choice result diverged")

    # Failed restores (wrong catalog, out-of-bounds cursor_line, null/bad form, bad digest) MUST preserve ctrl2 state, checkpoint & presentation!
    ctrl._checkpoint = cp_intro_l3
    cp_restore_btn.pressed.emit()
    _assert(U.deep_equal(pres.get_rendered_snapshot(), snap_intro_l3), "D-02: UI CheckpointRestoreButton mismatch")

    var anchor_diag: Dictionary = U.deep_copy(ctrl.get_spoiler_diagnostics())
    var anchor_form: Dictionary = U.deep_copy(ctrl.get_form_state())
    var anchor_snap: Dictionary = U.deep_copy(pres.get_rendered_snapshot())
    var anchor_cp: Dictionary = U.deep_copy(ctrl._checkpoint)

    var cp_oob: Dictionary = U.deep_copy(cp_intro_l3)
    cp_oob["lab_meta"]["cursor_line"] = 99
    var cp_wrong_cat: Dictionary = U.deep_copy(cp_intro_l3)
    cp_wrong_cat["lab_meta"]["catalog_path"] = ControllerScript.DEFAULT_CATALOG_PATH
    var cp_null_form: Dictionary = U.deep_copy(cp_intro_l3)
    cp_null_form["lab_meta"]["form"] = null
    var cp_bad_digest: Dictionary = U.deep_copy(cp_intro_l3)
    cp_bad_digest["lab_meta"]["catalog_digest"] = "0000bad"

    for bad_cp in [cp_oob, cp_wrong_cat, cp_null_form, cp_bad_digest]:
        var rr: Dictionary = ctrl.restore_checkpoint(bad_cp)
        _assert(not rr.ok, "D-02: bad checkpoint should fail")
        _assert(U.deep_equal(ctrl.get_spoiler_diagnostics(), anchor_diag), "D-02: failed restore altered diagnostics")
        _assert(U.deep_equal(ctrl.get_form_state(), anchor_form), "D-02: failed restore altered form")
        _assert(U.deep_equal(ctrl._checkpoint, anchor_cp), "D-02: failed restore altered stored checkpoint")
        _assert(U.deep_equal(pres.get_rendered_snapshot(), anchor_snap), "D-02: failed restore altered presentation")

    _cleanup_node(pres2)
    _cleanup_node(lab)
    _mark_done()


func _test_d03_input_guards_and_session_locks() -> void:
    var lab := _spawn_lab(Vector2(1280, 720))
    await process_frame
    var ctrl: Object = lab.get_controller()
    var pres: Control = lab.get_presentation()

    _assert(ctrl.initialize_session(ControllerScript.STAGE_CATALOG_PATH, "12345", "67890").ok, "D-03: init failed")

    # 1. All stage image/container nodes must ignore mouse input; dimmer must stop mouse input
    var bg_clip: Control = pres.find_child("StageBackgroundClip", true, false)
    var bg_rect: Control = pres.find_child("StageBackground", true, false)
    var port_layer: Control = pres.find_child("StagePortraitsLayer", true, false)
    var left_rect: Control = pres.find_child("LeftPortrait", true, false)
    var right_rect: Control = pres.find_child("RightPortrait", true, false)
    var dimmer: Control = pres.find_child("Dimmer", true, false)
    for img_ctrl in [bg_clip, bg_rect, port_layer, left_rect, right_rect]:
        _assert(img_ctrl.mouse_filter == Control.MOUSE_FILTER_IGNORE, "D-03: stage visual node %s must have MOUSE_FILTER_IGNORE" % img_ctrl.name)
    _assert(dimmer.mouse_filter == Control.MOUSE_FILTER_STOP, "D-03: dimmer must block outside clicks")

    # 2. Active-phase locks left settings while keeping CheckpointSaveButton enabled
    var draw_btn: Button = lab.find_child("DrawButton", true, false)
    var force_btn: Button = lab.find_child("ForceButton", true, false)
    var day_edit: LineEdit = lab.find_child("DayEdit", true, false)
    var cat_preset: OptionButton = lab.find_child("CatalogPresetOption", true, false)
    var cp_save_btn: Button = lab.find_child("CheckpointSaveButton", true, false)

    _assert(ctrl.trigger_forced("EVT_EV1C1_STAGE_SHOWCASE").ok, "D-03: force showcase failed")
    _assert(draw_btn.disabled and force_btn.disabled and (not day_edit.editable) and cat_preset.disabled, "D-03: left controls must be locked during active event")
    _assert(not cp_save_btn.disabled, "D-03: CheckpointSaveButton must stay enabled during active phase")
    cp_save_btn.pressed.emit()
    _assert(ctrl.has_checkpoint(), "D-03: saving checkpoint during active phase failed")

    # 3. ESC (ui_cancel) and echo key must NOT advance or cancel the event
    var esc_ev := InputEventAction.new()
    esc_ev.action = "ui_cancel"
    esc_ev.pressed = true
    pres._unhandled_input(esc_ev)
    _assert(ctrl.get_phase() == "intro_pending" and ctrl.get_cursor_line() == 0, "D-03: ESC must not advance or cancel")

    var echo_ev := InputEventKey.new()
    echo_ev.keycode = KEY_ENTER
    echo_ev.pressed = true
    echo_ev.echo = true
    pres._unhandled_input(echo_ev)
    _assert(ctrl.get_phase() == "intro_pending" and ctrl.get_cursor_line() == 0, "D-03: echo key must not advance")

    # 4. Rapid double-press on standalone EventPresentation before re-render must emit ONCE
    var p_guard := _spawn_pres(Vector2(800, 600))
    var adv_cnt := {"n": 0}
    p_guard.line_advance_requested.connect(func(_t, _idx): adv_cnt["n"] += 1)
    p_guard.present_view(ctrl.get_current_view(), 0)
    p_guard.trigger_primary_action()
    p_guard.trigger_primary_action()
    _assert(adv_cnt["n"] == 1, "D-03: _action_submitted latch failed to block double fire (%d)" % adv_cnt["n"])
    _cleanup_node(p_guard)

    # 5. Advancing intro line on Lab leaves Runner RNG/counter and Mock state untouched
    var diag_before: Dictionary = U.deep_copy(ctrl.get_spoiler_diagnostics())
    pres.trigger_primary_action()
    _assert(ctrl.get_phase() == "intro_pending" and ctrl.get_cursor_line() == 1, "D-03: line advance to 1 failed")
    var diag_after: Dictionary = ctrl.get_spoiler_diagnostics()
    _assert(U.deep_equal(diag_after["runner_debug"], diag_before["runner_debug"]), "D-03: line advance altered runner_debug")
    _assert(U.deep_equal(diag_after["mock_state"], diag_before["mock_state"]), "D-03: line advance altered mock_state")

    # Advance to choice_pending and test double choice press
    for i in 5:
        pres.trigger_primary_action()
    _assert(ctrl.get_phase() == "choice_pending", "D-03: expected choice_pending")
    pres.trigger_choice_by_index(0)
    pres.trigger_choice_by_index(0)
    _assert(ctrl.get_phase() == "result_pending" and ctrl.get_applied_count() == 1, "D-03: double choice must apply effect exactly once")

    _cleanup_node(lab)
    _mark_done()
