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
