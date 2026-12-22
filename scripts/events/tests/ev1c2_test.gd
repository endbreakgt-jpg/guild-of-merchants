extends SceneTree
## EV-1c-2「本編会話とEvent Labの表示共通化・プロローグ接続」ヘッドレス自動検証
##
## 実行:
##   G="$(bash tools/godot/resolve_godot43.sh)"
##   "$G" --headless --path . --script res://scripts/events/tests/ev1c2_test.gd

const StageViewScript = preload("res://scripts/events/ui/dialog_stage_view.gd")
const PresentationScript = preload("res://scripts/events/lab/event_presentation.gd")
const DialogPlayerScript = preload("res://ui/dialog_player.gd")
const DialogScript = preload("res://ui/Dialog.gd")

var _failures: Array[String] = []
var _case_count: int = 0
var _passed_count: int = 0
var _current_failed: bool = false
var _current_done: bool = false


func _initialize() -> void:
    call_deferred("_run_all")


func _run_all() -> void:
    await _run_case("B-02", _test_b02_flip_h_and_forbid_list)
    await _run_case("C-01", _test_c01_legacy_and_mixed_csv_resolution)
    await _run_case("C-02", _test_c02_mid_seq_start_and_injected_system)
    await _run_case("D-01-api", _test_d01_dialog_cycles_and_overlay)

    print("=== EV-1c-2 TEST SUMMARY ===")
    print("PASSED=%d/%d FAILED=%d" % [_passed_count, _case_count, _failures.size()])
    if not _failures.is_empty():
        for f in _failures:
            print("  FAIL: %s" % f)
        quit(1)
        return
    print("ALL %d/%d CASES PASSED" % [_passed_count, _case_count])
    quit(0)


func _run_case(id: String, fn: Callable) -> void:
    _case_count += 1
    _current_failed = false
    _current_done = false
    await fn.call()
    if not _current_done:
        _failures.append("%s: did not reach _mark_done()" % id)
        print("[NG] %s - incomplete" % id)
        return
    if _current_failed:
        print("[NG] %s - failed" % id)
    else:
        _passed_count += 1
        print("[OK] %s - passed" % id)


func _assert(cond: bool, msg: String) -> void:
    if not cond:
        _current_failed = true
        _failures.append(msg)


func _mark_done() -> void:
    _current_done = true


func _cleanup_node(n: Node) -> void:
    if n != null and is_instance_valid(n):
        if n.get_parent() != null:
            n.get_parent().remove_child(n)
        n.free()


func _spawn_pres(sz: Vector2 = Vector2(1180, 960)) -> Control:
    var holder := Control.new()
    holder.size = sz
    root.add_child(holder)
    var pres: Control = PresentationScript.new()
    holder.add_child(pres)
    return pres


func _test_b02_flip_h_and_forbid_list() -> void:
    var same_img := "res://data/events/fixtures/ev1c1/art/chara_left_merchant.png"
    var alt_img := "res://data/events/fixtures/ev1c1/art/chara_right_escort.png"
    var bg_img := "res://data/events/fixtures/ev1c1/art/bg_highway_day.png"

    var pres := _spawn_pres(Vector2(1180, 960))
    var sv: Control = pres.call("get_stage_view")
    _assert(sv != null, "B-02: EventPresentation must expose shared DialogStageView")
    _assert((sv.call("get_right_flip_forbidden_paths") as Array).is_empty(), "B-02: default right-flip forbidden list must be empty")

    var left_node: TextureRect = pres.find_child("LeftPortrait", true, false)
    var right_node: TextureRect = pres.find_child("RightPortrait", true, false)
    var bg_node: TextureRect = pres.find_child("StageBackground", true, false)
    var legacy_node: TextureRect = pres.find_child("Portrait", true, false)

    # 1. Same asset on left & right -> left flip_h=false, right flip_h=true, bg flip_h=false
    var v_same := {
        "phase": "intro_pending", "instance_id": "flip_1", "event_id": "E_FLIP", "category": "travel",
        "intro_lines": [
            {"seq": 10, "speaker": "商人", "text": "同一素材左右表示", "portrait": "", "stage": {"left": same_img, "right": same_img, "background": bg_img, "active_side": "right"}},
            {"seq": 20, "speaker": "護衛", "text": "右を別素材へ", "portrait": "", "stage": {"left": same_img, "right": alt_img, "background": bg_img, "active_side": "right"}},
            {"seq": 30, "speaker": "", "text": "右CLEAR", "portrait": "", "stage": {"left": same_img, "right": "", "background": bg_img, "active_side": "left"}},
            {"seq": 40, "speaker": "商人", "text": "禁止素材再表示", "portrait": "", "stage": {"left": same_img, "right": same_img, "background": bg_img, "active_side": "right"}},
        ],
    }
    pres.present_view(v_same, 0)
    await process_frame
    _assert(left_node.flip_h == false, "B-02: left portrait must not flip")
    _assert(right_node.flip_h == true, "B-02: right portrait must auto-flip when allowed")
    _assert(bg_node.flip_h == false, "B-02: background must not flip")
    # Shared Texture2D itself must remain intact (same Resource instance, not replaced with flipped copy)
    _assert(left_node.texture != null and right_node.texture != null, "B-02: textures missing")
    var snap0: Dictionary = pres.get_rendered_snapshot()
    _assert(snap0["stage"]["left"]["flip_h"] == false and snap0["stage"]["right"]["flip_h"] == true, "B-02: snapshot flip_h mismatch")

    # 2. Forbid same_img (using unnormalized path with backslash/dot-segment to verify normalization!)
    sv.call("set_right_flip_forbidden_paths", ["  res://data/events/fixtures/ev1c1/art/./chara_left_merchant.png  "])
    pres.present_view(v_same, 0) # forbidden on right
    _assert(left_node.flip_h == false and right_node.flip_h == false, "B-02: forbidden asset on right must set flip_h=false")

    # 3. Forbidden -> Normal asset (alt_img) -> CLEAR -> Re-display forbidden asset
    pres.present_view(v_same, 1) # alt_img is allowed -> true
    _assert(left_node.flip_h == false and right_node.flip_h == true, "B-02: switching from forbidden to normal must restore right flip_h=true")

    pres.present_view(v_same, 2) # right CLEAR -> false
    _assert(right_node.visible == false and right_node.flip_h == false, "B-02: cleared right slot must reset flip_h=false")

    pres.present_view(v_same, 3) # forbidden again -> false
    _assert(left_node.flip_h == false and right_node.flip_h == false, "B-02: re-displaying forbidden asset must keep flip_h=false")

    # 4. Simulated restore: forbid list still active -> forbidden=false; remove forbid -> normal=true
    pres.clear_presentation()
    _assert(left_node.flip_h == false and right_node.flip_h == false and bg_node.flip_h == false and legacy_node.flip_h == false, "B-02: clear must reset all flip_h")
    pres.present_view(v_same, 3)
    _assert(right_node.flip_h == false, "B-02: restore with forbidden asset must stay flip_h=false")

    sv.call("set_right_flip_forbidden_paths", [])
    pres.present_view(v_same, 3)
    _assert(right_node.flip_h == true, "B-02: restore after un-forbidding must flip_h=true")

    # 5. Legacy 5-column portrait must NEVER flip
    pres.present_view({
        "phase": "intro_pending", "instance_id": "leg_flip", "event_id": "E_LEG", "category": "travel",
        "intro_lines": [{"seq": 10, "speaker": "案内人", "text": "旧枠", "portrait": same_img}],
    }, 0)
    _assert(legacy_node.visible and legacy_node.flip_h == false, "B-02: legacy portrait must never flip")
    _assert(right_node.flip_h == false and left_node.flip_h == false, "B-02: stage flip_h leaked into legacy mode")

    # 6. Verify source file bytes on disk were untouched (check PNG signature)
    var f := FileAccess.open(same_img, FileAccess.READ)
    _assert(f != null and f.get_buffer(4) == PackedByteArray([0x89, 0x50, 0x4E, 0x47]), "B-02: source PNG mutated or unreadable")
    if f != null:
        f.close()

    _cleanup_node(pres.get_parent())
    _mark_done()


func _make_player_with_mock_dialog(csv_file_path: String) -> Dictionary:
    var root_n := Control.new()
    root.add_child(root_n)
    var dlg: Panel = DialogScript.new()
    dlg.name = "Dialog"
    # Provide expected @onready children so Dialog._ready() works cleanly
    var vb := VBoxContainer.new()
    vb.name = "VBoxContainer"
    var nm := Label.new()
    nm.name = "Name"
    var ct := RichTextLabel.new()
    ct.name = "Content"
    vb.add_child(nm)
    vb.add_child(ct)
    dlg.add_child(vb)
    var nx := TextureRect.new()
    nx.name = "Next"
    dlg.add_child(nx)
    var tm := Timer.new()
    tm.name = "TextDelay"
    dlg.add_child(tm)
    var pr := TextureRect.new()
    pr.name = "Portrait"
    dlg.add_child(pr)
    root_n.add_child(dlg)

    var dp: Node = DialogPlayerScript.new()
    dp.name = "DialogPlayer"
    dp.set("csv_path", csv_file_path)
    dp.set("dialog_ui_path", dlg.get_path())
    root_n.add_child(dp)

    return {"root": root_n, "dlg": dlg, "dp": dp}


func _write_temp_file(path: String, content: String) -> void:
    var f := FileAccess.open(path, FileAccess.WRITE)
    f.store_string(content)
    f.close()


func _test_c01_legacy_and_mixed_csv_resolution() -> void:
    # 1. Pure 5-col CSV
    var p5 := "/tmp/ev1c2_c01_5col.csv"
    _write_temp_file(p5, "\n".join([
        "id,seq,speaker,text,portrait",
        "leg_a,10,マルク,1行目,res://ui/portraits/hero_01.png",
        "leg_a,20,システム,2行目,",
    ]))
    var ctx5 := _make_player_with_mock_dialog(p5)
    await process_frame
    var dp5 = ctx5["dp"]
    _assert(not dp5.call("is_stage_mode_id", "leg_a"), "C-01: 5-col ID must be legacy mode")
    _assert((dp5.call("get_resolved_stage_for_seq", "leg_a", 10) as Dictionary).is_empty(), "C-01: legacy ID must return empty stage")
    _assert(dp5.call("play", "leg_a"), "C-01: play 5-col failed")
    _assert(ctx5["dlg"].get("is_dialog_mode") == true, "C-01: dialog should be active")
    _cleanup_node(ctx5["root"])

    # 2. 9-col CSV mixing unmigrated ID, extended ID (with CLEAR & ID boundary), and mixed portrait diagnostic
    var p9 := "/tmp/ev1c2_c01_9col.csv"
    var f_img := "res://ui/portraits/father_01.png"
    var h_img := "res://ui/portraits/hero_01.png"
    var bg := "res://ui/back/room_01.png"
    _write_temp_file(p9, "\n".join([
        "id,seq,speaker,text,portrait,portrait_left,portrait_right,active_side,background",
        "old_id,5,マルク,旧1,res://ui/portraits/hero_01.png,,,,",
        "old_id,10,マルク,旧2（空で消去）,,,,,",
        "ext_id,10,マルク,拡張1,,%s,%s,left,%s" % [h_img, f_img, bg],
        "ext_id,20,父親,混在テスト,res://ui/portraits/father_01.png,,,right,",
        "ext_id,30,システム,クリアテスト,,CLEAR,,none,CLEAR",
        "next_id,5,父親,別ID境界,,,%s,right," % f_img,
    ]))
    var ctx9 := _make_player_with_mock_dialog(p9)
    await process_frame
    var dp9 = ctx9["dp"]
    _assert(not dp9.call("is_stage_mode_id", "old_id"), "C-01: unmigrated 9-col ID with 4 empty cols must stay legacy mode")
    _assert(dp9.call("is_stage_mode_id", "ext_id"), "C-01: ext_id must be stage mode")
    _assert(dp9.call("is_stage_mode_id", "next_id"), "C-01: next_id must be stage mode")
    # Diagnostic recorded for mixed legacy portrait on ext_id#20
    var diags: Array = dp9.get("stage_diagnostics")
    var found_mixed := false
    for d in diags:
        if String(d).find("mixed legacy portrait") >= 0 and String(d).find("ext_id#20") >= 0:
            found_mixed = true
    _assert(found_mixed, "C-01: expected mixed legacy portrait diagnostic on ext_id#20, got %s" % str(diags))

    var s10: Dictionary = dp9.call("get_resolved_stage_for_seq", "ext_id", 10)
    _assert(s10["left"] == h_img and s10["right"] == f_img and s10["background"] == bg and s10["active_side"] == "left", "C-01: ext_id#10 mismatch: %s" % str(s10))
    var s20: Dictionary = dp9.call("get_resolved_stage_for_seq", "ext_id", 20)
    _assert(s20["left"] == h_img and s20["right"] == f_img and s20["background"] == bg and s20["active_side"] == "right", "C-01: ext_id#20 inherit mismatch: %s" % str(s20))
    var s30: Dictionary = dp9.call("get_resolved_stage_for_seq", "ext_id", 30)
    _assert(s30["left"] == "" and s30["right"] == f_img and s30["background"] == "" and s30["active_side"] == "none", "C-01: ext_id#30 CLEAR mismatch: %s" % str(s30))
    var sn5: Dictionary = dp9.call("get_resolved_stage_for_seq", "next_id", 5)
    _assert(sn5["left"] == "" and sn5["right"] == f_img and sn5["background"] == "" and sn5["active_side"] == "right", "C-01: next_id must NOT inherit ext_id stage")

    # Also check legacy old_id#5 -> #10 clears portrait
    _assert(dp9.call("play", "old_id"), "C-01: play old_id failed")
    var p_node: TextureRect = ctx9["dlg"].find_child("Portrait", true, false)
    if p_node != null:
        _assert(dp9.get("_last_displayed_portrait") == "res://ui/portraits/hero_01.png", "C-01: old_id#5 portrait not applied")
    ctx9["dp"].call("_on_dialog_advanced", 1)
    _assert(dp9.get("_last_displayed_portrait") == "", "C-01: old_id#10 empty portrait must clear")

    _cleanup_node(ctx9["root"])
    _mark_done()


func _test_c02_mid_seq_start_and_injected_system() -> void:
    var p := "/tmp/ev1c2_c02.csv"
    var f_img := "res://ui/portraits/father_01.png"
    var h_img := "res://ui/portraits/hero_01.png"
    var bg := "res://ui/back/room_01.png"
    _write_temp_file(p, "\n".join([
        "id,seq,speaker,text,portrait,portrait_left,portrait_right,active_side,background",
        "p_test,5,父親,開始,,,%s,right,%s" % [f_img, bg],
        "p_test,10,マルク,左登場,,%s,,left," % h_img,
        "p_test,15,父親,右強調,,,,right,",
        "p_test,56,DEV,beat,,,,,",
        "p_test,62,システム,入手,,,,none,",
        "p_test,110,父親,最後,,,,right,",
        "p_test,111,DEV,story_map_travel RE0001 RE0003,,,,,",
    ]))
    var ctx := _make_player_with_mock_dialog(p)
    await process_frame
    var dp = ctx["dp"]
    var dlg = ctx["dlg"]

    var events: Array = []
    dp.line_started.connect(func(id: String, seq: int, row: Dictionary):
        events.append({"id": id, "seq": seq, "sp": String(row.get("speaker", ""))})
    )

    # 1. Start mid-conversation at seq=15 -> must inherit hero/father/room and NOT fire past DEV
    _assert(dp.call("play_from_seq", "p_test", 15), "C-02: play_from_seq 15 failed")
    await process_frame
    var st15: Dictionary = dp.get("_last_displayed_stage")
    _assert(st15["left"] == h_img and st15["right"] == f_img and st15["background"] == bg and st15["active_side"] == "right", "C-02: seq15 stage mismatch: %s" % str(st15))

    # 2. Inject 2 consecutive system messages while at seq=15!
    dp.call("show_system_message", "通知1")
    dp.call("show_system_message", "通知2")
    var ev_count_before: int = events.size()
    # Advance to injected 通知1 (visible index 1)
    dlg.current_index = 1
    dlg.advanced.emit(1)
    await process_frame
    var t_lines: Array = dlg.get("text_to_display")
    _assert(t_lines[1] == "通知1" and t_lines[2] == "通知2", "C-02: consecutive system message order mismatch: %s" % str(t_lines))
    _assert(events.size() == ev_count_before, "C-02: injected system row 1 must not emit line_started")
    _assert(dlg.character_name.text == "システム", "C-02: injected system speaker mismatch")
    # Advance to injected 通知2 (visible index 2)
    dlg.current_index = 2
    dlg.advanced.emit(2)
    await process_frame
    _assert(events.size() == ev_count_before, "C-02: injected system row 2 must not emit line_started")
    # Advance to next script row (seq=62, visible index 3) -> MUST fire DEV seq=56 once, then line_started seq=62
    dlg.current_index = 3
    dlg.advanced.emit(3)
    await process_frame
    var found_56 := 0
    var found_62 := 0
    for ev in events:
        if ev["seq"] == 56: found_56 += 1
        if ev["seq"] == 62: found_62 += 1
    _assert(found_56 == 1 and found_62 == 1, "C-02: expected DEV56=1 and line62=1, got %s" % str(events))

    # 3. Start at seq=62 -> NO past DEV56 replay, stage kept with active_side=none!
    dlg.stop_dialog()
    events.clear()
    _assert(dp.call("play_from_seq", "p_test", 62), "C-02: play_from_seq 62 failed")
    await process_frame
    var st62: Dictionary = dp.get("_last_displayed_stage")
    _assert(st62["left"] == h_img and st62["right"] == f_img and st62["background"] == bg and st62["active_side"] == "none", "C-02: seq62 stage mismatch: %s" % str(st62))
    for ev in events:
        _assert(ev["seq"] != 56, "C-02: past DEV 56 must NOT replay when starting at seq=62")

    # 4. Start at seq=110 -> NO past DEV56 replay, stage kept with active_side=right!
    dlg.stop_dialog()
    events.clear()
    _assert(dp.call("play_from_seq", "p_test", 110), "C-02: play_from_seq 110 failed")
    await process_frame
    var st110: Dictionary = dp.get("_last_displayed_stage")
    _assert(st110["left"] == h_img and st110["right"] == f_img and st110["background"] == bg and st110["active_side"] == "right", "C-02: seq110 stage mismatch: %s" % str(st110))
    for ev in events:
        _assert(ev["seq"] != 56, "C-02: past DEV 56 must NOT replay when starting at seq=110")

    _cleanup_node(ctx["root"])
    _mark_done()


func _test_d01_dialog_cycles_and_overlay() -> void:
    var p := "/tmp/ev1c2_d01.csv"
    var f_img := "res://ui/portraits/father_01.png"
    var h_img := "res://ui/portraits/hero_01.png"
    var bg := "res://ui/back/room_01.png"
    _write_temp_file(p, "\n".join([
        "id,seq,speaker,text,portrait,portrait_left,portrait_right,active_side,background",
        "dlg_cyc,5,父親,1行目,,%s,%s,right,%s" % [h_img, f_img, bg],
        "dlg_cyc,10,マルク,2行目,,,,left,",
    ]))
    var ctx := _make_player_with_mock_dialog(p)
    await process_frame
    var dp = ctx["dp"]
    var dlg = ctx["dlg"]
    var sv: Control = dlg.call("get_stage_view")
    _assert(sv != null, "D-01-api: Dialog must own DialogStageView")

    # 3 cycles: open -> verify stage & flip_h -> advance -> close -> verify clean & input freed
    for cyc in range(3):
        _assert(dp.call("play", "dlg_cyc"), "D-01-api: play failed cyc=%d" % cyc)
        await process_frame
        _assert(dlg.get("is_dialog_mode") == true and sv.visible == true, "D-01-api: dialog/stage not visible cyc=%d" % cyc)
        var s0: Dictionary = dlg.call("get_stage_snapshot")
        _assert(s0["left"]["flip_h"] == false and s0["right"]["flip_h"] == true, "D-01-api: flip_h mismatch cyc=%d" % cyc)
        _assert(s0["left"]["modulate"] == Color(0.60, 0.60, 0.60, 1.0) and s0["right"]["modulate"] == Color(1, 1, 1, 1), "D-01-api: modulate mismatch cyc=%d" % cyc)
        # Overlay suspend -> stage hidden, blocker hidden, input freed; resume -> restored
        dlg.call("suspend_for_overlay")
        _assert(dlg.get("is_dialog_mode") == false and sv.visible == false, "D-01-api: suspend failed")
        var blk: Control = dlg.get("_blocker")
        _assert(blk != null and blk.visible == false, "D-01-api: blocker must hide during suspend")
        dlg.call("resume_from_overlay")
        _assert(dlg.get("is_dialog_mode") == true and sv.visible == true and blk.visible == true, "D-01-api: resume failed")
        # Beat pause keeps blocker and hides only EventWindow
        dlg.call("stop_dialog_keep_blocker")
        var win_p: Control = sv.call("get_window_panel")
        _assert(blk.visible == true and win_p.visible == false and sv.visible == true, "D-01-api: beat pause mismatch")
        # Stop cleanly clears all stage visuals and hides blocker
        dlg.call("stop_dialog")
        var s_end: Dictionary = dlg.call("get_stage_snapshot")
        _assert(not s_end["enabled"] and not s_end["background"]["visible"] and not s_end["left"]["visible"] and not s_end["right"]["visible"], "D-01-api: stop must clear stage")
        _assert(not s_end["left"]["flip_h"] and not s_end["right"]["flip_h"], "D-01-api: stop must reset flip_h")
        _assert(blk.visible == false and sv.visible == false, "D-01-api: blocker/stage lingered after stop")

    # Standalone system notification after stage dialog must have ZERO residual art
    _assert(dp.call("play", "dlg_cyc"), "D-01-api: reopen failed")
    dlg.call("stop_dialog")
    dp.call("show_system_message", "単独システム通知")
    var s_sys: Dictionary = dlg.call("get_stage_snapshot")
    _assert(not s_sys["enabled"] and not s_sys["background"]["visible"] and not s_sys["left"]["visible"] and not s_sys["right"]["visible"], "D-01-api: standalone notification leaked previous stage")
    _assert(dlg.character_name.text == "システム", "D-01-api: standalone speaker mismatch")
    dlg.call("stop_dialog")

    _cleanup_node(ctx["root"])
    _mark_done()


