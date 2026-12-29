extends SceneTree
## EV-1b Event Lab・独立イベントUI 局所自動検証スクリプト (B-01〜D-03)
## 実行: godot --headless --path . --script res://scripts/events/tests/ev1b_test.gd
## 全期待ID完了かつ失敗0件で exit 0、1件でも失敗/未完了なら exit 1。

const U = preload("res://scripts/events/event_util.gd")
const LabScene = preload("res://scenes/event_lab/event_lab.tscn")
const PresentationScene = preload("res://scenes/event_lab/event_presentation.tscn")
const ControllerScript = preload("res://scripts/events/lab/event_lab_controller.gd")
const Formatter = preload("res://scripts/events/lab/event_effect_formatter.gd")

const EXPECTED_CASE_IDS := [
    "B-01", "B-02",
    "C-01", "C-02", "C-03", "C-04",
    "D-01", "D-02", "D-03",
    "R-01", "R-02", "R-03",
]

var _failures: Array[String] = []
var _results: Array[Dictionary] = []
var _case_completed: bool = false


func _initialize() -> void:
    call_deferred("_run_all")


func _run_all() -> void:
    _run_case("B-01", _test_b01_presentation_display)
    _run_case("B-02", _test_b02_choices_and_effects_display)
    _run_case("C-01", _test_c01_main_flow_and_locks)
    _run_case("C-02", _test_c02_alternate_routes)
    _run_case("C-03", _test_c03_input_exclusivity_and_errors)
    _run_case("C-04", _test_c04_effect_rejection_and_halt)
    _run_case("D-01", _test_d01_seeds_context_presets_and_trigger)
    _run_case("D-02", _test_d02_repro_logs_and_diagnostics)
    _run_case("D-03", _test_d03_checkpoint_save_restore)
    _run_case("R-01", _test_r01_checkpoint_mutual_consistency)
    _run_case("R-02", _test_r02_ui_sync_prevents_begin_on_error)
    _run_case("R-03", _test_r03_restore_form_and_type_validation)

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

    print("=== EV-1b TEST SUMMARY ===")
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


func _spawn_lab() -> Control:
    var lab := LabScene.instantiate() as Control
    root.add_child(lab)
    return lab


func _cleanup_node(n: Node) -> void:
    if n != null and is_instance_valid(n):
        if n.get_parent() != null:
            n.get_parent().remove_child(n)
        n.free()


func _test_b01_presentation_display() -> void:
    # 1. Real fixture EVT_TRAVEL_ESCORT_CHECK: seq 10->20 (reverse order in CSV), speaker, fallback portrait
    var lab := _spawn_lab()
    var ctrl = lab.get_controller()
    var pres = lab.get_presentation()

    _assert(ctrl.is_catalog_loaded(), "B-01: default catalog failed to load")
    var b: Dictionary = ctrl.trigger_forced("EVT_TRAVEL_ESCORT_CHECK")
    _assert(b.ok and ctrl.get_phase() == "intro_pending", "B-01: forced escort check failed")

    var snap0: Dictionary = pres.get_rendered_snapshot()
    _assert(snap0["visible"] == true, "B-01: presentation not visible on intro")
    _assert(snap0["speaker"] == "マルク", "B-01: expected seq10 speaker マルク, got %s" % snap0["speaker"])
    _assert(snap0["body"].find("街道の角で、荷車が一台道を塞いでいる。") >= 0, "B-01: seq10 text mismatch")
    _assert(snap0["portrait_fallback_visible"] == true and snap0["portrait_has_texture"] == false, "B-01: missing hero_01.png should fallback cleanly")

    pres.trigger_primary_action()
    var snap1: Dictionary = pres.get_rendered_snapshot()
    _assert(snap1["speaker"] == "護衛" and snap1["body"].find("少し様子が変ですぜ") >= 0, "B-01: seq20 line mismatch")
    _assert(snap1["portrait_visible"] == false and snap1["portrait_fallback_visible"] == false, "B-01: empty portrait should hide frame/fallback")
    _cleanup_node(lab)

    # 2. EV-1b showcase fixture: guide.png real Texture2D -> empty speaker/portrait (no linger!) -> long wrapping text + BBCode literal
    var lab2 := _spawn_lab()
    var ctrl2 = lab2.get_controller()
    var pres2 = lab2.get_presentation()
    _assert(ctrl2.initialize_session(ControllerScript.SHOWCASE_CATALOG_PATH, "12345", "67890").ok, "B-01: showcase load failed")
    _assert(ctrl2.trigger_forced("EVT_TRAVEL_EV1B_SHOWCASE").ok, "B-01: showcase begin failed")

    var s0: Dictionary = pres2.get_rendered_snapshot()
    _assert(s0["speaker"] == "案内役", "B-01: expected 案内役")
    _assert(s0["portrait_visible"] == true and s0["portrait_has_texture"] == true, "B-01: guide.png failed to load as Texture2D")
    _assert(s0["body"].find("半角カンマ,") >= 0 and s0["body"].find("\"引用符\"") >= 0, "B-01: punctuation/quote lost")

    pres2.trigger_primary_action()
    var s1: Dictionary = pres2.get_rendered_snapshot()
    _assert(s1["speaker"] == "", "B-01: previous speaker 案内役 lingered on empty speaker line")
    _assert(s1["portrait_visible"] == false and s1["portrait_has_texture"] == false, "B-01: previous guide.png lingered on empty portrait line")
    _assert(s1["body"].find("[b]BBCode無効[/b]") >= 0, "B-01: BBCode tag was stripped or evaluated")

    pres2.trigger_primary_action()
    var s2: Dictionary = pres2.get_rendered_snapshot()
    _assert(s2["speaker"] == "旅商人" and s2["body"].length() > 120, "B-01: long text mismatch")
    _assert(s2["portrait_fallback_visible"] == true, "B-01: missing_portrait fallback not shown")
    _cleanup_node(lab2)
    _mark_done()


func _test_b02_choices_and_effects_display() -> void:
    # 7 effect types order + explicit sign + empty effect + rejected effect + no leaked future outcome
    var lab := _spawn_lab()
    var ctrl = lab.get_controller()
    var pres = lab.get_presentation()
    _assert(ctrl.initialize_session(ControllerScript.SHOWCASE_CATALOG_PATH, "12345", "67890").ok, "B-02: showcase load failed")

    # Path A: 7 effects in order
    ctrl.trigger_forced("EVT_TRAVEL_EV1B_SHOWCASE")
    pres.trigger_primary_action() # line 1
    pres.trigger_primary_action() # line 2
    _assert(pres.get_rendered_snapshot()["effects_visible"] == false, "B-02: effects must not show during intro")
    pres.trigger_primary_action() # confirm_intro -> choice_pending

    var cs: Dictionary = pres.get_rendered_snapshot()
    _assert(cs["phase"] == "choice_pending" and cs["choices_visible"] == true and cs["choices_texts"].size() == 2, "B-02: choice_pending view mismatch")
    _assert(cs["effects_visible"] == false, "B-02: choice_pending must not expose effects")
    pres.trigger_choice_by_index(0) # choice_all_seven -> auto effect -> result_pending line 0

    var rs0: Dictionary = pres.get_rendered_snapshot()
    _assert(rs0["phase"] == "result_pending" and rs0["effects_visible"] == false, "B-02: multi-line result should show effects on final line")
    pres.trigger_primary_action() # result line 1 (final)

    var rs1: Dictionary = pres.get_rendered_snapshot()
    var effs: Array = rs1["effects_texts"]
    _assert(rs1["effects_visible"] == true and effs.size() == 7, "B-02: expected 7 formatted effect rows, got %d" % effs.size())
    if effs.size() == 7:
        _assert(effs[0].find("+120G") >= 0, "B-02: money_delta mismatch: %s" % effs[0])
        _assert(effs[1].find("test_wheat -3") >= 0, "B-02: cargo_delta mismatch: %s" % effs[1])
        _assert(effs[2].find("+2日") >= 0, "B-02: travel_days_delta mismatch: %s" % effs[2])
        _assert(effs[3].find("商隊状態 -4") >= 0, "B-02: convoy_condition_delta mismatch: %s" % effs[3])
        _assert(effs[4].find("信用 0") >= 0, "B-02: reputation_delta zero mismatch: %s" % effs[4])
        _assert(effs[5].find("info_bridge_repair") >= 0, "B-02: information_gain mismatch: %s" % effs[5])
        _assert(effs[6].find("ev1b_showcase_flag = ON") >= 0, "B-02: flag_set mismatch: %s" % effs[6])
    pres.trigger_primary_action() # ack_result

    # Path B: empty effects -> "変化なし"
    ctrl.trigger_forced("EVT_TRAVEL_EV1B_SHOWCASE")
    pres.trigger_primary_action()
    pres.trigger_primary_action()
    pres.trigger_primary_action()
    pres.trigger_choice_by_index(1) # choice_empty_effects
    var rs_empty: Dictionary = pres.get_rendered_snapshot()
    _assert(rs_empty["effects_texts"].size() == 1 and rs_empty["effects_texts"][0].find("変化なし") >= 0, "B-02: empty effects must show 変化なし")
    _cleanup_node(lab)
    _mark_done()


func _test_c01_main_flow_and_locks() -> void:
    var lab := _spawn_lab()
    var ctrl = lab.get_controller()
    var pres = lab.get_presentation()
    var draw_btn: Button = lab.find_child("DrawButton", true, false)
    var force_btn: Button = lab.find_child("ForceButton", true, false)

    # 1. escort_count=0 -> only choice_detour, +1日
    ctrl.apply_preset("escort_off")
    _assert(draw_btn.disabled == false and force_btn.disabled == false, "C-01: draw/force should be enabled in idle")
    _assert(ctrl.trigger_forced("EVT_TRAVEL_ESCORT_CHECK").ok, "C-01: forced escort_check failed")
    _assert(draw_btn.disabled == true and force_btn.disabled == true, "C-01: draw/force must lock during active event")

    pres.trigger_primary_action()
    pres.trigger_primary_action()
    var cview: Dictionary = pres.get_rendered_snapshot()
    _assert(cview["choices_texts"].size() == 1 and cview["choices_texts"][0].find("迂回路") >= 0, "C-01: escort_off should show only detour choice")
    pres.trigger_choice_by_index(0)

    var rview: Dictionary = pres.get_rendered_snapshot()
    _assert(rview["body"].find("1日遅れた") >= 0, "C-01: detour result text mismatch")
    _assert(rview["effects_texts"].size() == 1 and rview["effects_texts"][0].find("+1日") >= 0, "C-01: detour effect +1日 mismatch")
    _assert(ctrl.get_applied_count() == 1, "C-01: mock applied_count should be 1")
    pres.trigger_primary_action()
    _assert(ctrl.get_phase() == "completed" and pres.get_rendered_snapshot()["visible"] == false, "C-01: window must close on ack")
    _assert(draw_btn.disabled == false, "C-01: draw button should unlock after completed")

    # 2. escort_count=1 after cooldown expires -> 2 choices incl escort
    ctrl.apply_preset("escort_on")
    ctrl.increment_day(3)
    _assert(ctrl.trigger_forced("EVT_TRAVEL_ESCORT_CHECK").ok, "C-01: escort_on after cooldown failed")
    pres.trigger_primary_action()
    pres.trigger_primary_action()
    _assert(pres.get_rendered_snapshot()["choices_texts"].size() == 2, "C-01: expected 2 choices with escort_count=1")
    pres.trigger_choice_by_index(0) # choice_escort
    _assert(ctrl.get_phase() == "result_pending" and ctrl.get_applied_count() == 2, "C-01: expected applied_count=2")
    pres.trigger_primary_action()
    _assert(ctrl.get_phase() == "completed", "C-01: expected completed")

    _cleanup_node(lab)
    _mark_done()


func _test_c02_alternate_routes() -> void:
    var lab := _spawn_lab()
    var ctrl = lab.get_controller()
    var pres = lab.get_presentation()

    # 1. EVT_TRAVEL_AUTO_REPORT: no intro -> direct result -> 変化なし
    _assert(ctrl.trigger_forced("EVT_TRAVEL_AUTO_REPORT").ok, "C-02: auto report failed")
    var ar_snap: Dictionary = pres.get_rendered_snapshot()
    _assert(ctrl.get_phase() == "result_pending" and ar_snap["body"].find("追い風に恵まれ") >= 0, "C-02: auto report did not jump to result")
    _assert(ar_snap["effects_texts"].size() == 1 and ar_snap["effects_texts"][0].find("変化なし") >= 0, "C-02: expected 変化なし")
    pres.trigger_primary_action()

    # 2. EVT_TRAVEL_NO_CHOICE_INTRO: weight=0 excluded from normal draw, succeeds on force -> intro -> result (test_grain +2)
    _assert(ctrl.trigger_forced("EVT_TRAVEL_NO_CHOICE_INTRO").ok, "C-02: no-choice intro force failed")
    _assert(ctrl.get_phase() == "intro_pending", "C-02: expected intro_pending")
    pres.trigger_primary_action()
    var nci_snap: Dictionary = pres.get_rendered_snapshot()
    _assert(ctrl.get_phase() == "result_pending" and nci_snap["effects_texts"][0].find("test_grain +2") >= 0, "C-02: cargo +2 mismatch")
    pres.trigger_primary_action()

    # 3. Personal festival rumor with festival_on vs festival_off
    ctrl.apply_preset("festival_on")
    _assert(ctrl.trigger_forced("EVT_PERSONAL_FESTIVAL_RUMOR").ok, "C-02: festival_on force failed")
    pres.trigger_primary_action()
    pres.trigger_choice_by_index(0)
    _assert(ctrl.get_phase() == "result_pending", "C-02: festival result failed")
    pres.trigger_primary_action()

    ctrl.apply_preset("festival_off")
    _assert(not ctrl.trigger_forced("EVT_PERSONAL_FESTIVAL_RUMOR").ok, "C-02: festival_off force should reject without fallback")
    var none_res: Dictionary = ctrl.trigger_draw()
    _assert(none_res.ok and none_res.outcome == "none" and pres.get_rendered_snapshot()["visible"] == false, "C-02: festival_off normal draw must yield NONE with no window")

    # 4. Confirm weight=0 event is never picked in normal travel draw
    ctrl.initialize_session(ControllerScript.DEFAULT_CATALOG_PATH, "12345", "67890")
    for i in 10:
        ctrl.increment_day(1)
        var dr: Dictionary = ctrl.trigger_draw()
        _assert(dr.ok, "C-02: travel draw failed at %d" % i)
        _assert(dr.get("event_id", "") != "EVT_TRAVEL_NO_CHOICE_INTRO", "C-02: weight=0 event must never be drawn normally")
        if ctrl.get_phase() == "intro_pending":
            pres.trigger_primary_action()
            pres.trigger_primary_action()
            if ctrl.get_phase() == "choice_pending":
                pres.trigger_choice_by_index(0)
        if ctrl.get_phase() == "result_pending":
            pres.trigger_primary_action()

    _cleanup_node(lab)
    _mark_done()


func _test_c03_input_exclusivity_and_errors() -> void:
    # 1. Standalone Presentation latch & duplicate signal prevention before re-render
    var solo_pres := PresentationScene.instantiate() as Control
    root.add_child(solo_pres)
    var intro_emit_cnt := [0]
    solo_pres.line_advance_requested.connect(func(_p, _i): intro_emit_cnt[0] += 1)
    solo_pres.present_view({
        "phase": "intro_pending",
        "instance_id": "evrun_000001",
        "intro_lines": [
            {"seq": 10, "speaker": "A", "text": "line 1", "portrait": ""},
            {"seq": 20, "speaker": "A", "text": "line 2", "portrait": ""},
        ],
    }, 0)
    solo_pres.trigger_primary_action()
    solo_pres.trigger_primary_action() # blocked by _action_submitted latch
    _assert(intro_emit_cnt[0] == 1, "C-03: standalone presentation allowed double advance")
    _cleanup_node(solo_pres)

    # 2. Full EventLab locks, redraw invariance, choice spam, ESC/Next in choice, settings lock
    var lab := _spawn_lab()
    var ctrl = lab.get_controller()
    var pres = lab.get_presentation()

    ctrl.trigger_forced("EVT_TRAVEL_ESCORT_CHECK")
    var snap_before_redraw: Dictionary = ctrl.get_spoiler_diagnostics()["runner_debug"]
    # Calling present_view repeatedly or triggering choice while in intro must do nothing
    pres.present_view(ctrl.get_current_view(), ctrl.get_cursor_line())
    pres.trigger_choice_by_index(0)
    _assert(U.deep_equal(ctrl.get_spoiler_diagnostics()["runner_debug"], snap_before_redraw), "C-03: redraw or invalid op altered runner state")

    pres.trigger_primary_action() # line 0 -> line 1
    _assert(ctrl.get_cursor_line() == 1 and ctrl.get_phase() == "intro_pending", "C-03: expected line 1")

    pres.trigger_primary_action() # confirm_intro -> choice_pending
    _assert(ctrl.get_phase() == "choice_pending", "C-03: expected choice_pending")

    # Pressing action (次へ) during choice_pending must do nothing; ESC ui_cancel must do nothing
    var snap_choice: Dictionary = ctrl.get_spoiler_diagnostics()["runner_debug"]
    pres.trigger_primary_action()
    var esc_ev := InputEventAction.new()
    esc_ev.action = &"ui_cancel"
    esc_ev.pressed = true
    pres._unhandled_input(esc_ev)
    _assert(ctrl.get_phase() == "choice_pending" and U.deep_equal(ctrl.get_spoiler_diagnostics()["runner_debug"], snap_choice), "C-03: ESC or Next during choice mutated state")

    # Choice button spam -> applied only ONCE
    pres.trigger_choice_by_index(0)
    pres.trigger_choice_by_index(0)
    _assert(ctrl.get_phase() == "result_pending" and ctrl.get_applied_count() == 1, "C-03: choice spam caused duplicate apply")

    # Editing settings/presets locked while active
    _assert(not ctrl.apply_preset("escort_off").ok, "C-03: preset change must fail during active event")
    _assert(not ctrl.initialize_session(ControllerScript.DEFAULT_CATALOG_PATH, "1", "2").ok, "C-03: session reset must fail during active event")

    _cleanup_node(lab)
    _mark_done()


func _test_c04_effect_rejection_and_halt() -> void:
    var lab := _spawn_lab()
    var ctrl = lab.get_controller()
    var pres = lab.get_presentation()

    # 1. Mock reject mode -> no success dialog text, displays 効果を適用できませんでした（試験）+ reason, count=0, then next trial works
    _assert(ctrl.set_mock_reject_mode(true, "warehouse_full").ok, "C-04: mock reject toggle failed")
    _assert(ctrl.trigger_forced("EVT_TRAVEL_ESCORT_CHECK").ok, "C-04: force failed")
    # Attempting to change reject mode mid-event must fail
    _assert(not ctrl.set_mock_reject_mode(false, "").ok, "C-04: reject mode changed mid-event")

    pres.trigger_primary_action()
    pres.trigger_primary_action()
    pres.trigger_choice_by_index(0)

    var rview: Dictionary = pres.get_rendered_snapshot()
    _assert(ctrl.get_phase() == "result_pending" and ctrl.get_applied_count() == 0, "C-04: applied_count must remain 0 on reject")
    _assert(rview["body"].find("効果を適用できませんでした（試験）") >= 0 and rview["body"].find("warehouse_full") >= 0, "C-04: reject message/reason missing")
    _assert(rview["body"].find("脱輪") < 0 and rview["body"].find("待ち伏せ") < 0, "C-04: success dialog leaked on reject")
    _assert(rview["effects_texts"].size() == 1 and rview["effects_texts"][0].find("適用なし") >= 0, "C-04: expected 適用なし")

    pres.trigger_primary_action() # ack_result -> completed
    _assert(ctrl.get_phase() == "completed", "C-04: expected completed after rejected ack")

    # Turn off reject mode and verify next trial succeeds
    _assert(ctrl.set_mock_reject_mode(false, "mock_rejected").ok, "C-04: mock un-reject failed")
    _assert(ctrl.trigger_forced("EVT_TRAVEL_AUTO_REPORT").ok, "C-04: next trial after rejection failed")
    _assert(ctrl.get_applied_count() == 1, "C-04: expected applied_count=1 after accepted trial")
    pres.trigger_primary_action()

    # 2. Unexpected halt state: explicit discard required
    ctrl._enter_halt("simulated_api_error", "simulated failure")
    _assert(ctrl.is_halted() and not ctrl.can_begin_event(), "C-04: halted state must disable begin")
    _assert(not ctrl.discard_halted_session(false).ok, "C-04: discard without confirmation must fail")
    _assert(ctrl.discard_halted_session(true).ok and not ctrl.is_halted() and ctrl.get_phase() == "idle", "C-04: discard with confirmation should reset to idle")

    _cleanup_node(lab)
    _mark_done()


func _test_d01_seeds_context_presets_and_trigger() -> void:
    var lab := _spawn_lab()
    var ctrl = lab.get_controller()
    var big_seed := "9223372036854775000" # > 2^53

    _assert(ctrl.initialize_session(ControllerScript.DEFAULT_CATALOG_PATH, big_seed, "67890").ok, "D-01: >2^53 seed init failed")
    _assert(ctrl.get_status_summary()["travel_seed"] == big_seed, "D-01: big seed not preserved verbatim")
    _assert(not ctrl.initialize_session(ControllerScript.DEFAULT_CATALOG_PATH, "12.5", "67890").ok, "D-01: decimal seed should fail")
    _assert(not ctrl.initialize_session(ControllerScript.DEFAULT_CATALOG_PATH, "", "67890").ok, "D-01: empty seed should fail")

    # Invalid form inputs (float/negative/out of range) rejected without advancing trigger or RNG
    var snap0: Dictionary = ctrl.get_spoiler_diagnostics()["runner_debug"]
    var trig_before: int = ctrl.get_next_trigger_seq()
    var bad_form: Dictionary = ctrl.get_form_state()
    bad_form["day"] = "1.5"
    ctrl.set_form_state(bad_form)
    _assert(not ctrl.trigger_draw().ok, "D-01: float day should fail")
    _assert(ctrl.get_next_trigger_seq() == trig_before and U.deep_equal(ctrl.get_spoiler_diagnostics()["runner_debug"], snap0), "D-01: bad day mutated trigger/RNG")

    var bad_form2 := ControllerScript.create_default_form()
    bad_form2["none_weight"] = "1000001"
    ctrl.set_form_state(bad_form2)
    _assert(not ctrl.trigger_draw().ok, "D-01: none_weight > 1000000 should fail")
    _assert(ctrl.get_next_trigger_seq() == trig_before, "D-01: bad none_weight mutated trigger")

    # Optional field omission (omitting world_tags disables festival rumor)
    var omit_form := ControllerScript.create_default_form()
    omit_form["category"] = "personal"
    omit_form["world_tags"] = {"enabled": false, "value": "festival"}
    ctrl.set_form_state(omit_form)
    _assert(not ctrl.trigger_forced("EVT_PERSONAL_FESTIVAL_RUMOR").ok, "D-01: omitted world_tags must make festival condition false")
    _assert(ctrl.get_next_trigger_seq() == trig_before, "D-01: rejected force should not advance trigger")

    # Accepted event advances trigger; date regression rejects and keeps trigger & RNG unchanged
    ctrl.set_form_state(ControllerScript.create_default_form())
    _assert(ctrl.trigger_forced("EVT_TRAVEL_AUTO_REPORT").ok, "D-01: valid auto report failed")
    _assert(ctrl.get_next_trigger_seq() == trig_before + 1, "D-01: trigger did not increment on accept")
    ctrl.advance_or_ack_result()

    var reg_form: Dictionary = ctrl.get_form_state()
    reg_form["day"] = "5" # < 10
    ctrl.set_form_state(reg_form)
    var snap_before_reg: Dictionary = ctrl.get_spoiler_diagnostics()["runner_debug"]
    _assert(not ctrl.trigger_draw().ok, "D-01: date regression must fail")
    _assert(ctrl.get_next_trigger_seq() == trig_before + 1 and U.deep_equal(ctrl.get_spoiler_diagnostics()["runner_debug"], snap_before_reg), "D-01: date regression mutated state")

    _cleanup_node(lab)
    _mark_done()


func _test_d02_repro_logs_and_diagnostics() -> void:
    # Same seed + same inputs + same choices across 2 sessions -> identical results & RNG
    var run_seq := func() -> Dictionary:
        var ctrl := ControllerScript.new()
        ctrl.initialize_session(ControllerScript.DEFAULT_CATALOG_PATH, "555555", "777777")
        var f := ControllerScript.create_default_form()
        f["none_weight"] = "25"
        ctrl.set_form_state(f)
        var trace: Array = []
        for i in 5:
            ctrl.increment_day(1)
            var b: Dictionary = ctrl.trigger_draw()
            trace.append({"o": b.outcome, "e": b.event_id})
            if ctrl.get_phase() == "intro_pending":
                ctrl.advance_or_confirm_intro()
                if ctrl.get_phase() == "intro_pending":
                    ctrl.advance_or_confirm_intro()
            if ctrl.get_phase() == "choice_pending":
                ctrl.select_choice("choice_detour")
            if ctrl.get_phase() == "result_pending":
                trace.append(ctrl.get_current_view()["applied_effects"])
                ctrl.advance_or_ack_result()
        return {"trace": trace, "diag": ctrl.get_spoiler_diagnostics()["runner_debug"]}

    var s1: Dictionary = run_seq.call()
    var s2: Dictionary = run_seq.call()
    _assert(U.deep_equal(s1, s2), "D-02: same seed + inputs diverged across sessions")

    # Lab scene: diagnostics initially hidden, toggling open does not alter Runner state; logs capped at 200
    var lab := _spawn_lab()
    var ctrl = lab.get_controller()
    var diag_toggle: CheckButton = lab.find_child("DiagnosticsToggle", true, false)
    var diag_view: TextEdit = lab.find_child("DiagnosticsView", true, false)
    _assert(diag_toggle.button_pressed == false and diag_view.visible == false, "D-02: spoiler diagnostics must be hidden by default")

    var snap: Dictionary = ctrl.get_spoiler_diagnostics()["runner_debug"]
    diag_toggle.button_pressed = true
    _assert(diag_view.visible == true and U.deep_equal(ctrl.get_spoiler_diagnostics()["runner_debug"], snap), "D-02: opening diagnostics altered state")
    diag_toggle.button_pressed = false

    for k in 250:
        ctrl._append_log("LINE_%d" % k)
    _assert(ctrl.get_logs().size() == 200, "D-02: logs must be capped at 200")

    _cleanup_node(lab)
    _mark_done()


func _test_d03_checkpoint_save_restore() -> void:
    var lab := _spawn_lab()
    var ctrl = lab.get_controller()
    var pres = lab.get_presentation()

    # Cannot restore without checkpoint
    _assert(not ctrl.restore_checkpoint().ok, "D-03: restore without checkpoint should fail")

    # 1. Save at intro line 2 (index=1), advance to choice/result/completed, then restore -> exact line 2!
    ctrl.trigger_forced("EVT_TRAVEL_ESCORT_CHECK")
    ctrl.advance_or_confirm_intro() # now at line_index=1
    _assert(ctrl.get_phase() == "intro_pending" and ctrl.get_cursor_line() == 1, "D-03: setup line 2 failed")
    _assert(ctrl.save_checkpoint().ok, "D-03: save at intro line 2 failed")
    var cp_intro: Dictionary = U.deep_copy(ctrl._checkpoint)

    # Advance past intro, select choice, complete
    ctrl.advance_or_confirm_intro() # choice_pending
    _assert(ctrl.save_checkpoint().ok, "D-03: save at choice_pending failed")
    var cp_choice: Dictionary = U.deep_copy(ctrl._checkpoint)
    ctrl.select_choice("choice_escort") # -> result_pending
    _assert(ctrl.save_checkpoint().ok, "D-03: save at result_pending failed")
    var cp_result: Dictionary = U.deep_copy(ctrl._checkpoint)
    var applied_at_result: int = ctrl.get_applied_count()
    ctrl.advance_or_ack_result() # completed

    # Restore intro line 2
    _assert(ctrl.restore_checkpoint(cp_intro).ok, "D-03: restore intro line 2 failed")
    _assert(ctrl.get_phase() == "intro_pending" and ctrl.get_cursor_line() == 1, "D-03: intro line 2 cursor mismatch")
    _assert(pres.get_rendered_snapshot()["speaker"] == "護衛" and ctrl.get_applied_count() == 0, "D-03: intro restore applied_count/view mismatch")

    # Restore result_pending -> must NOT re-apply mock effect!
    _assert(ctrl.restore_checkpoint(cp_result).ok, "D-03: restore result_pending failed")
    _assert(ctrl.get_phase() == "result_pending" and ctrl.get_applied_count() == applied_at_result, "D-03: result_pending re-applied mock!")
    _assert(pres.get_rendered_snapshot()["phase"] == "result_pending", "D-03: presentation not synced to result_pending")

    # Restore choice_pending -> verify same choice produces same next state
    _assert(ctrl.restore_checkpoint(cp_choice).ok, "D-03: restore choice_pending failed")
    _assert(ctrl.get_phase() == "choice_pending" and pres.get_rendered_snapshot()["choices_texts"].size() == 2, "D-03: choice restore view mismatch")

    # 2. Invalid checkpoint (corrupted cursor_line, catalog mismatch, corrupted mock) rejected with zero mutation
    var snap_keep: Dictionary = ctrl.get_spoiler_diagnostics()
    var bad_cp1: Dictionary = U.deep_copy(cp_intro)
    bad_cp1["lab_meta"]["cursor_line"] = 99
    _assert(not ctrl.restore_checkpoint(bad_cp1).ok, "D-03: out-of-bounds cursor_line must fail")
    _assert(U.deep_equal(ctrl.get_spoiler_diagnostics(), snap_keep), "D-03: state mutated on bad cursor restore")

    var bad_cp2: Dictionary = U.deep_copy(cp_choice)
    bad_cp2["mock_state"]["applied_count"] = 999
    _assert(not ctrl.restore_checkpoint(bad_cp2).ok, "D-03: mismatched mock state must fail")
    _assert(U.deep_equal(ctrl.get_spoiler_diagnostics(), snap_keep), "D-03: state mutated on bad mock restore")

    var bad_cp3: Dictionary = U.deep_copy(cp_choice)
    bad_cp3["lab_meta"]["catalog_digest"] = "bad_digest"
    _assert(not ctrl.restore_checkpoint(bad_cp3).ok, "D-03: mismatched catalog_digest must fail")

    # Reset clears checkpoint
    ctrl.advance_or_ack_result() # first complete or exit? wait: in choice_pending cannot init_session; select & ack first
    ctrl.select_choice("choice_detour")
    ctrl.advance_or_ack_result()
    _assert(ctrl.initialize_session(ControllerScript.DEFAULT_CATALOG_PATH, "12345", "67890").ok, "D-03: session re-init failed")
    _assert(not ctrl.has_checkpoint(), "D-03: session re-init must clear checkpoint")

    # R-05a style self-check: premature abort must NOT pass
    var saved_c := _case_completed
    var aborted := _execute_case_callable("ABORT_CHECK", func(): return, false)
    _case_completed = saved_c
    _assert(aborted.status == "NG", "D-03: aborted test check must return NG")

    _cleanup_node(lab)
    _mark_done()


func _test_r01_checkpoint_mutual_consistency() -> void:
    var ctrl: Object = ControllerScript.new()
    _assert(ctrl.initialize_session(ControllerScript.DEFAULT_CATALOG_PATH, "12345", "67890").ok, "R-01: init failed")

    # Save checkpoints at distinct phases for tampering tests
    _assert(ctrl.save_checkpoint().ok, "R-01: save idle checkpoint failed")
    var cp_idle: Dictionary = U.deep_copy(ctrl._checkpoint)

    # NONE completed checkpoint (personal + festival_off guarantees NONE)
    var f_none: Dictionary = ControllerScript.create_default_form()
    f_none["category"] = "personal"
    _assert(ctrl.set_form_state(f_none).ok, "R-01: set personal form failed")
    ctrl.apply_preset("festival_off")
    var b_none: Dictionary = ctrl.trigger_draw()
    _assert(b_none.ok and b_none.outcome == "none", "R-01: expected none draw")
    _assert(ctrl.save_checkpoint().ok, "R-01: save NONE completed checkpoint failed")
    var cp_none: Dictionary = U.deep_copy(ctrl._checkpoint)

    # choice_pending and result_pending checkpoints
    _assert(ctrl.initialize_session(ControllerScript.DEFAULT_CATALOG_PATH, "12345", "67890").ok, "R-01: re-init failed")
    _assert(ctrl.set_form_state(ControllerScript.create_default_form()).ok, "R-01: reset form failed")
    ctrl.increment_day(1)
    _assert(ctrl.trigger_forced("EVT_TRAVEL_ESCORT_CHECK").ok, "R-01: trigger escort failed")
    ctrl.advance_or_confirm_intro()
    ctrl.advance_or_confirm_intro()
    _assert(ctrl.get_phase() == "choice_pending", "R-01: expected choice_pending")
    _assert(ctrl.save_checkpoint().ok, "R-01: save choice checkpoint failed")
    var cp_choice: Dictionary = U.deep_copy(ctrl._checkpoint)

    _assert(ctrl.select_choice("choice_detour").ok, "R-01: select detour failed")
    _assert(ctrl.get_phase() == "result_pending", "R-01: expected result_pending")
    _assert(ctrl.save_checkpoint().ok, "R-01: save result checkpoint failed")
    var cp_res: Dictionary = U.deep_copy(ctrl._checkpoint)
    _assert(ctrl.advance_or_ack_result().ok, "R-01: ack result failed")

    # Live anchor state distinct from saved checkpoints
    ctrl.increment_day(3)
    var assert_reject := func(tampered: Dictionary, label: String) -> void:
        var snap_diag: Dictionary = U.deep_copy(ctrl.get_spoiler_diagnostics())
        var snap_form: Dictionary = U.deep_copy(ctrl.get_form_state())
        var snap_sum: Dictionary = U.deep_copy(ctrl.get_status_summary())
        snap_sum.erase("last_error")
        snap_sum.erase("status_note")
        var res: Dictionary = ctrl.restore_checkpoint(tampered)
        _assert(not res.ok, "R-01: %s must be rejected" % label)
        _assert(U.deep_equal(ctrl.get_spoiler_diagnostics(), snap_diag), "R-01: %s mutated diagnostics" % label)
        _assert(U.deep_equal(ctrl.get_form_state(), snap_form), "R-01: %s mutated form" % label)
        var after_sum: Dictionary = U.deep_copy(ctrl.get_status_summary())
        after_sum.erase("last_error")
        after_sum.erase("status_note")
        _assert(U.deep_equal(after_sum, snap_sum), "R-01: %s mutated summary" % label)

    # 1a. result_pending with missing mock record
    var cp_missing_rec: Dictionary = U.deep_copy(cp_res)
    cp_missing_rec["mock_state"]["records"] = {}
    cp_missing_rec["mock_state"]["applied_count"] = 0
    assert_reject.call(cp_missing_rec, "result_pending missing mock record")

    # 1b. result_pending with mismatched Runner vs MockAdapter request/receipt
    var cp_diff_rec: Dictionary = U.deep_copy(cp_res)
    var rec_keys: Array = cp_diff_rec["mock_state"]["records"].keys()
    _assert(rec_keys.size() == 1, "R-01: expected 1 record in cp_res")
    var rk: String = String(rec_keys[0])
    cp_diff_rec["mock_state"]["records"][rk]["receipt"]["reason"] = "tampered_receipt"
    assert_reject.call(cp_diff_rec, "result_pending receipt mismatch")

    var cp_diff_req: Dictionary = U.deep_copy(cp_res)
    cp_diff_req["mock_state"]["records"][rk]["request"]["day"] = 999
    assert_reject.call(cp_diff_req, "result_pending request mismatch")

    # 2. choice_pending with premature mock record for active instance
    var cp_choice_mock: Dictionary = U.deep_copy(cp_choice)
    var ch_inst: String = String(cp_choice_mock["runner_state"]["active"]["instance_id"])
    cp_choice_mock["mock_state"]["records"]["evreq_" + ch_inst] = U.deep_copy(cp_res["mock_state"]["records"][rk])
    assert_reject.call(cp_choice_mock, "choice_pending with premature mock record")

    # 3a. idle with non-empty mock ledger
    var cp_idle_mock: Dictionary = U.deep_copy(cp_idle)
    cp_idle_mock["mock_state"] = U.deep_copy(cp_res["mock_state"])
    assert_reject.call(cp_idle_mock, "idle with non-empty mock ledger")

    # 3b. NONE completed with bogus mock record for active instance
    var cp_none_mock: Dictionary = U.deep_copy(cp_none)
    var none_inst: String = String(cp_none_mock["runner_state"]["active"]["instance_id"])
    cp_none_mock["mock_state"]["records"]["evreq_" + none_inst] = U.deep_copy(cp_res["mock_state"]["records"][rk])
    assert_reject.call(cp_none_mock, "NONE completed with mock record")

    # 4. next_trigger_seq != runner.counter + 1
    var cp_bad_seq: Dictionary = U.deep_copy(cp_res)
    cp_bad_seq["lab_meta"]["next_trigger_seq"] = int(cp_bad_seq["lab_meta"]["next_trigger_seq"]) + 5
    assert_reject.call(cp_bad_seq, "next_trigger_seq mismatch vs counter")

    # 5. lab_meta seed != runner rng seed
    var cp_bad_tseed: Dictionary = U.deep_copy(cp_res)
    cp_bad_tseed["lab_meta"]["travel_seed"] = "99999999"
    assert_reject.call(cp_bad_tseed, "travel_seed mismatch")

    var cp_bad_pseed: Dictionary = U.deep_copy(cp_res)
    cp_bad_pseed["lab_meta"]["personal_seed"] = "88888888"
    assert_reject.call(cp_bad_pseed, "personal_seed mismatch")

    # 6. catalog_path or catalog_digest mismatch
    var cp_bad_cpath: Dictionary = U.deep_copy(cp_res)
    cp_bad_cpath["lab_meta"]["catalog_path"] = "res://data/events/fixtures/ev1b_presentation_fixture.json"
    assert_reject.call(cp_bad_cpath, "catalog_path mismatch")

    var cp_bad_cdigest: Dictionary = U.deep_copy(cp_res)
    cp_bad_cdigest["lab_meta"]["catalog_digest"] = "deadbeef0000"
    assert_reject.call(cp_bad_cdigest, "catalog_digest mismatch")

    # Valid checkpoint still restores cleanly
    _assert(ctrl.restore_checkpoint(cp_res).ok, "R-01: valid cp_res restore failed")
    _assert(ctrl.get_phase() == "result_pending", "R-01: expected restored result_pending")

    _mark_done()


func _test_r02_ui_sync_prevents_begin_on_error() -> void:
    var lab := _spawn_lab()
    var ctrl: Object = lab.get_controller()
    var mock_check: CheckBox = lab.find_child("MockRejectCheck", true, false)
    var mock_reason: LineEdit = lab.find_child("MockReasonEdit", true, false)
    var day_edit: LineEdit = lab.find_child("DayEdit", true, false)
    var day_plus_btn: Button = lab.find_child("DayPlusButton", true, false)
    var draw_btn: Button = lab.find_child("DrawButton", true, false)
    var force_btn: Button = lab.find_child("ForceButton", true, false)
    var preset_fest_on: Button = lab.find_child("Preset_festival_on", true, false)
    var cp_save_btn: Button = lab.find_child("CheckpointSaveButton", true, false)
    var error_banner: Label = lab.find_child("ErrorBanner", true, false)

    # First configure a valid reject reason so any stale value would be dangerous if reused
    _assert(ctrl.set_mock_reject_mode(true, "古い拒否理由").ok, "R-02: initial valid reject setup failed")

    # Direct controller test: clearing reason must not leave old reason active on trigger
    var r_empty: Dictionary = ctrl.set_mock_reject_mode(true, "   ")
    _assert(not r_empty.ok and r_empty.code == "invalid_reject_reason", "R-02: expected invalid_reject_reason")
    var snap_direct: Dictionary = U.deep_copy(ctrl.get_spoiler_diagnostics())
    var r_forced: Dictionary = ctrl.trigger_forced("EVT_TRAVEL_ESCORT_CHECK")
    _assert(not r_forced.ok and r_forced.code == "invalid_reject_reason", "R-02: trigger_forced must block empty reject reason")
    _assert(U.deep_equal(ctrl.get_spoiler_diagnostics(), snap_direct), "R-02: direct trigger altered state on invalid reject reason")

    # UI level: check MockRejectCheck and set MockReasonEdit to "" -> Draw, Force, CheckpointSave must abort and show error
    mock_check.button_pressed = true
    mock_reason.text = ""
    var snap_ui: Dictionary = U.deep_copy(ctrl.get_spoiler_diagnostics())
    var sum_ui: Dictionary = U.deep_copy(ctrl.get_status_summary())

    draw_btn.pressed.emit()
    _assert(ctrl.get_phase() == "idle", "R-02: DrawButton started event with empty reject reason")
    _assert(U.deep_equal(ctrl.get_spoiler_diagnostics(), snap_ui), "R-02: DrawButton mutated diagnostics with empty reject reason")
    _assert(ctrl.get_current_trigger_id() == sum_ui["next_trigger_id"], "R-02: DrawButton incremented trigger id on error")
    _assert(error_banner.text.find("invalid_reject_reason") != -1, "R-02: ErrorBanner did not show invalid_reject_reason after draw")

    force_btn.pressed.emit()
    _assert(ctrl.get_phase() == "idle", "R-02: ForceButton started event with empty reject reason")
    _assert(U.deep_equal(ctrl.get_spoiler_diagnostics(), snap_ui), "R-02: ForceButton mutated diagnostics with empty reject reason")
    _assert(error_banner.text.find("invalid_reject_reason") != -1, "R-02: ErrorBanner did not show invalid_reject_reason after force")

    cp_save_btn.pressed.emit()
    _assert(not ctrl.has_checkpoint(), "R-02: CheckpointSaveButton saved checkpoint despite invalid reject reason")

    # UI level: invalid DayEdit text must prevent Draw, Force, Day+1, and Preset
    mock_check.button_pressed = false
    mock_reason.text = "試験用模擬拒否"
    day_edit.text = "abc"
    snap_ui = U.deep_copy(ctrl.get_spoiler_diagnostics())

    draw_btn.pressed.emit()
    _assert(ctrl.get_phase() == "idle" and U.deep_equal(ctrl.get_spoiler_diagnostics(), snap_ui), "R-02: DrawButton ran with invalid day")
    _assert(error_banner.text.find("invalid_day") != -1, "R-02: ErrorBanner missing invalid_day after draw")

    force_btn.pressed.emit()
    _assert(ctrl.get_phase() == "idle" and U.deep_equal(ctrl.get_spoiler_diagnostics(), snap_ui), "R-02: ForceButton ran with invalid day")

    day_plus_btn.pressed.emit()
    _assert(day_edit.text == "abc" and U.deep_equal(ctrl.get_spoiler_diagnostics(), snap_ui), "R-02: DayPlusButton ignored invalid day error")

    preset_fest_on.pressed.emit()
    _assert(day_edit.text == "abc" and U.deep_equal(ctrl.get_spoiler_diagnostics(), snap_ui), "R-02: Preset button mutated diagnostics under invalid day")

    # Active-phase checkpoint save via UI button must still succeed once day is valid
    var preset_escort_on: Button = lab.find_child("Preset_escort_on", true, false)
    day_edit.text = "10"
    day_edit.text_changed.emit("10")
    preset_escort_on.pressed.emit()
    var r_trig: Dictionary = ctrl.trigger_forced("EVT_TRAVEL_ESCORT_CHECK")
    _assert(r_trig.ok, "R-02: force after valid day failed (%s)" % str(r_trig))
    ctrl.advance_or_confirm_intro()
    ctrl.advance_or_confirm_intro()
    cp_save_btn.pressed.emit()
    _assert(ctrl.has_checkpoint(), "R-02: CheckpointSaveButton must save during active phase")
    var saved_cp_snap: Dictionary = U.deep_copy(ctrl._checkpoint)

    # R-02a: Complete event, enter invalid day, attempt re-save -> must reject, keep previous checkpoint, keep state, and restore cleanly
    _assert(ctrl.select_choice("choice_detour").ok, "R-02a: select detour failed")
    _assert(ctrl.advance_or_ack_result().ok, "R-02a: ack result failed")
    day_edit.text = "abc"
    snap_ui = U.deep_copy(ctrl.get_spoiler_diagnostics())
    cp_save_btn.pressed.emit()
    _assert(error_banner.text.find("invalid_day") != -1, "R-02a: ErrorBanner did not display invalid_day on invalid checkpoint save")
    _assert(U.deep_equal(ctrl._checkpoint, saved_cp_snap), "R-02a: invalid save overwrote previous valid checkpoint via UI")
    _assert(U.deep_equal(ctrl.get_spoiler_diagnostics(), snap_ui), "R-02a: invalid save mutated Runner/Mock/RNG state")

    var r_save_bad: Dictionary = ctrl.save_checkpoint()
    _assert(not r_save_bad.ok and r_save_bad.code == "invalid_day", "R-02a: direct save_checkpoint must reject invalid_day")
    _assert(U.deep_equal(ctrl._checkpoint, saved_cp_snap), "R-02a: direct invalid save overwrote previous valid checkpoint")
    _assert(U.deep_equal(ctrl.get_spoiler_diagnostics(), snap_ui), "R-02a: direct invalid save mutated Runner/Mock/RNG state")

    var cp_restore_btn: Button = lab.find_child("CheckpointRestoreButton", true, false)
    cp_restore_btn.pressed.emit()
    _assert(ctrl.get_phase() == "choice_pending" and day_edit.text == "10", "R-02a: expected restored choice_pending and day=10")

    _cleanup_node(lab)
    _mark_done()


func _test_r03_restore_form_and_type_validation() -> void:
    var ctrl: Object = ControllerScript.new()
    _assert(ctrl.initialize_session(ControllerScript.DEFAULT_CATALOG_PATH, "12345", "67890").ok, "R-03: init failed")
    _assert(ctrl.trigger_forced("EVT_TRAVEL_ESCORT_CHECK").ok, "R-03: trigger failed")
    _assert(ctrl.advance_or_confirm_intro().ok, "R-03: intro advance failed")
    _assert(ctrl.save_checkpoint().ok, "R-03: save valid checkpoint failed")
    var cp_valid: Dictionary = U.deep_copy(ctrl._checkpoint)

    # Advance live session to a different state so failed restores can be verified non-mutating
    _assert(ctrl.advance_or_confirm_intro().ok, "R-03: advance to choice failed")
    ctrl.increment_day(2)

    # Empty form must be rejected by build_context_from_form directly too
    _assert(not ctrl.build_context_from_form({}).ok, "R-03: build_context_from_form({}) must fail")

    var assert_bad := func(cp: Dictionary, label: String) -> void:
        var snap_diag: Dictionary = U.deep_copy(ctrl.get_spoiler_diagnostics())
        var snap_form: Dictionary = U.deep_copy(ctrl.get_form_state())
        var snap_sum: Dictionary = U.deep_copy(ctrl.get_status_summary())
        snap_sum.erase("last_error")
        snap_sum.erase("status_note")
        var res: Dictionary = ctrl.restore_checkpoint(cp)
        _assert(not res.ok, "R-03: %s must be rejected" % label)
        _assert(U.deep_equal(ctrl.get_spoiler_diagnostics(), snap_diag), "R-03: %s mutated diagnostics" % label)
        _assert(U.deep_equal(ctrl.get_form_state(), snap_form), "R-03: %s mutated form" % label)
        var after_sum: Dictionary = U.deep_copy(ctrl.get_status_summary())
        after_sum.erase("last_error")
        after_sum.erase("status_note")
        _assert(U.deep_equal(after_sum, snap_sum), "R-03: %s mutated summary" % label)

    # 1. Missing or wrong type lab_meta
    var cp_no_meta: Dictionary = U.deep_copy(cp_valid)
    cp_no_meta.erase("lab_meta")
    assert_bad.call(cp_no_meta, "missing lab_meta")

    var cp_str_meta: Dictionary = U.deep_copy(cp_valid)
    cp_str_meta["lab_meta"] = "bad"
    assert_bad.call(cp_str_meta, "non-dict lab_meta")

    # 2. Wrong types in lab_meta fields
    var cp_bad_cpath_type: Dictionary = U.deep_copy(cp_valid)
    cp_bad_cpath_type["lab_meta"]["catalog_path"] = 123
    assert_bad.call(cp_bad_cpath_type, "non-string catalog_path")

    var cp_bad_rej_type: Dictionary = U.deep_copy(cp_valid)
    cp_bad_rej_type["lab_meta"]["reject_effects"] = "true"
    assert_bad.call(cp_bad_rej_type, "non-bool reject_effects")

    var cp_bad_seq_type: Dictionary = U.deep_copy(cp_valid)
    cp_bad_seq_type["lab_meta"]["next_trigger_seq"] = "bad"
    assert_bad.call(cp_bad_seq_type, "non-int next_trigger_seq")

    var cp_neg_cur: Dictionary = U.deep_copy(cp_valid)
    cp_neg_cur["lab_meta"]["cursor_line"] = -1
    assert_bad.call(cp_neg_cur, "negative cursor_line")

    # 3. Null / empty form {} (must NOT fall back to _form_state)
    var cp_null_form: Dictionary = U.deep_copy(cp_valid)
    cp_null_form["lab_meta"]["form"] = null
    assert_bad.call(cp_null_form, "null form")
    _assert(ctrl.restore_checkpoint(cp_null_form).code == "checkpoint_invalid_form", "R-03a: expected checkpoint_invalid_form for null form")

    var cp_empty_form: Dictionary = U.deep_copy(cp_valid)
    cp_empty_form["lab_meta"]["form"] = {}
    assert_bad.call(cp_empty_form, "empty form dict")

    # 4. Non-dict form
    var cp_arr_form: Dictionary = U.deep_copy(cp_valid)
    cp_arr_form["lab_meta"]["form"] = [1, 2]
    assert_bad.call(cp_arr_form, "array form")

    # 5. Missing required key / missing optional key / extra unknown key
    var cp_missing_key: Dictionary = U.deep_copy(cp_valid)
    cp_missing_key["lab_meta"]["form"].erase("day")
    assert_bad.call(cp_missing_key, "form missing day")

    var cp_missing_opt: Dictionary = U.deep_copy(cp_valid)
    cp_missing_opt["lab_meta"]["form"].erase("escort_count")
    assert_bad.call(cp_missing_opt, "form missing escort_count")

    var cp_extra_key: Dictionary = U.deep_copy(cp_valid)
    cp_extra_key["lab_meta"]["form"]["unexpected_key"] = "x"
    assert_bad.call(cp_extra_key, "form extra key")

    # 6. Malformed optional entry structure & wrong basic field type
    var cp_opt_str: Dictionary = U.deep_copy(cp_valid)
    cp_opt_str["lab_meta"]["form"]["escort_count"] = "yes"
    assert_bad.call(cp_opt_str, "optional entry string")

    var cp_opt_bad_en: Dictionary = U.deep_copy(cp_valid)
    cp_opt_bad_en["lab_meta"]["form"]["escort_count"] = {"enabled": "true", "value": "1"}
    assert_bad.call(cp_opt_bad_en, "optional enabled non-bool")

    var cp_opt_no_val: Dictionary = U.deep_copy(cp_valid)
    cp_opt_no_val["lab_meta"]["form"]["escort_count"] = {"enabled": true}
    assert_bad.call(cp_opt_no_val, "optional entry missing value")

    var cp_opt_bad_val_type: Dictionary = U.deep_copy(cp_valid)
    cp_opt_bad_val_type["lab_meta"]["form"]["escort_count"] = {"enabled": true, "value": 1}
    assert_bad.call(cp_opt_bad_val_type, "optional value non-string")

    var cp_opt_bad_int: Dictionary = U.deep_copy(cp_valid)
    cp_opt_bad_int["lab_meta"]["form"]["escort_count"] = {"enabled": true, "value": "not_int"}
    assert_bad.call(cp_opt_bad_int, "optional int invalid content")

    var cp_bad_day_type: Dictionary = U.deep_copy(cp_valid)
    cp_bad_day_type["lab_meta"]["form"]["day"] = 1
    assert_bad.call(cp_bad_day_type, "basic day non-string")

    # Valid checkpoint still restores cleanly after all rejected attempts
    _assert(ctrl.restore_checkpoint(cp_valid).ok, "R-03: valid checkpoint restore failed")
    _assert(ctrl.get_phase() == "intro_pending" and ctrl.get_cursor_line() == 1, "R-03: expected restored intro_pending line 1")

    _mark_done()
