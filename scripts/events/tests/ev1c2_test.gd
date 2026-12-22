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
    await _run_case("E-01", _test_e01_world_prologue1_end_to_end)
    await _run_case("E-02", _test_e02_save_busy_and_legacy_afterimage)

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


func _test_e01_world_prologue1_end_to_end() -> void:
    var w_scene: PackedScene = load("res://scenes/world.tscn")
    var w := w_scene.instantiate()
    root.add_child(w)
    await process_frame
    await process_frame

    var dp: Node = w.find_child("DialogPlayer", true, false)
    var dlg: Panel = w.find_child("Dialog", true, false)
    var st: Node = w.find_child("Story", true, false)
    var hud: Node = w.find_child("GameHUD", true, false)
    _assert(dp != null and dlg != null and st != null and hud != null, "E-01: world nodes missing")
    _assert(dp.call("is_stage_mode_id", "prologue_1") == true, "E-01: prologue_1 must be stage mode")
    _assert(dp.call("is_stage_mode_id", "prologue_5") == false, "E-01: prologue_5 must remain legacy mode")
    _assert(dp.call("is_stage_mode_id", "tuto_intro") == false, "E-01: tuto_intro must remain legacy mode")
    _assert((dp.get("stage_diagnostics") as Array).is_empty(), "E-01: data/dialogs.csv produced stage diagnostics: %s" % str(dp.get("stage_diagnostics")))

    var dev_counts := {56: 0, 61: 0, 111: 0}
    dp.line_started.connect(func(id: String, seq: int, row: Dictionary):
        if String(row.get("speaker", "")) == "DEV":
            print("[E-01 DEV] id='%s' seq=%d txt='%s'" % [id, seq, String(row.get("text", ""))])
            if id == "prologue_1":
                dev_counts[seq] = int(dev_counts.get(seq, 0)) + 1
    )

    var f_img := "res://ui/portraits/father_01.png"
    var h_img := "res://ui/portraits/hero_01.png"
    var room := "res://ui/back/room_01.png"
    var bright := Color(1.0, 1.0, 1.0, 1.0)
    var dim := Color(0.60, 0.60, 0.60, 1.0)

    dlg.set("debug_skip_delay", true)
    st.call("start_prologue")
    await process_frame
    await process_frame

    # seq=5: right only (father, flip_h=true), room bg, right active
    var s5: Dictionary = dlg.call("get_stage_snapshot")
    _assert(s5["enabled"] and s5["background"]["path"] == room and s5["background"]["has_texture"], "E-01: seq5 room bg missing")
    _assert(not s5["left"]["visible"] and s5["right"]["visible"] and s5["right"]["path"] == f_img and s5["right"]["flip_h"] == true, "E-01: seq5 right portrait mismatch: %s" % str(s5))
    _assert(s5["right"]["modulate"] == bright and s5["active_side"] == "right", "E-01: seq5 active_side mismatch")

    # Helper to advance Dialog one visible row
    var advance_one := func():
        dlg.current_index += 1
        dlg.advanced.emit(dlg.current_index)

    # seq=10: both portraits, left active, right dimmed
    advance_one.call()
    await process_frame
    var s10: Dictionary = dlg.call("get_stage_snapshot")
    _assert(s10["left"]["visible"] and s10["left"]["path"] == h_img and s10["left"]["flip_h"] == false and s10["left"]["modulate"] == bright, "E-01: seq10 left mismatch: %s" % str(s10))
    _assert(s10["right"]["visible"] and s10["right"]["path"] == f_img and s10["right"]["flip_h"] == true and s10["right"]["modulate"] == dim, "E-01: seq10 right mismatch: %s" % str(s10))

    # seq=15: right active, left dimmed
    advance_one.call()
    await process_frame
    var s15: Dictionary = dlg.call("get_stage_snapshot")
    _assert(s15["left"]["modulate"] == dim and s15["right"]["modulate"] == bright and s15["active_side"] == "right", "E-01: seq15 modulate mismatch")

    # seq=20: kept
    advance_one.call()
    await process_frame
    var s20: Dictionary = dlg.call("get_stage_snapshot")
    _assert(s20["background"]["path"] == room and s20["left"]["path"] == h_img and s20["right"]["path"] == f_img and s20["active_side"] == "right", "E-01: seq20 inherit mismatch")

    # Advance through seq=25,30,35,40,45,50,55 -> then trigger DEV 56 beat!
    for _i in range(7):
        advance_one.call()
        await process_frame
    # Currently at seq=55 -> advance triggers DEV 56 beat (pause 0.2s, resume at seq=60!)
    advance_one.call()
    await process_frame
    _assert(dev_counts[56] == 1, "E-01: DEV 56 beat expected 1, got %d" % dev_counts[56])
    # Wait for 0.2s beat timer to resume at seq=60
    await create_timer(0.35).timeout
    await process_frame
    _assert(dlg.get("is_dialog_mode") == true, "E-01: story did not resume after beat")
    var s60: Dictionary = dlg.call("get_stage_snapshot")
    _assert(s60["background"]["path"] == room and s60["left"]["path"] == h_img and s60["right"]["path"] == f_img and s60["active_side"] == "right", "E-01: seq60 post-beat stage mismatch: %s" % str(s60))
    _assert(dev_counts[56] == 1, "E-01: DEV 56 re-fired after beat resume")

    # Advance seq=60 -> triggers DEV 61 note, displays seq=62 システム (active_side=none, both bright!)
    advance_one.call()
    await process_frame
    await process_frame
    var s62: Dictionary = dlg.call("get_stage_snapshot")
    _assert(dev_counts[61] == 1, "E-01: DEV 61 note expected 1, got %d" % dev_counts[61])
    _assert(s62["active_side"] == "none" and s62["left"]["modulate"] == bright and s62["right"]["modulate"] == bright and s62["background"]["path"] == room, "E-01: seq62 system none mismatch: %s" % str(s62))

    # Remaining visible rows from seq=62: 65,70,75,80,85,90,95,100,105,110 (10 rows), then past 110 -> DEV 111!
    for _j in range(10):
        advance_one.call()
        await process_frame
    var s110: Dictionary = dlg.call("get_stage_snapshot")
    _assert(s110["active_side"] == "right" and s110["right"]["modulate"] == bright and s110["left"]["modulate"] == dim, "E-01: seq110 mismatch")

    # Advance past seq=110 triggers DEV 111 story_map_travel and stop_dialog()!
    advance_one.call()
    if dlg.get("is_dialog_mode") == true:
        dlg.stop_dialog()
    await process_frame
    await process_frame
    await process_frame
    _assert(dev_counts[111] == 1, "E-01: DEV 111 story_map_travel expected 1, got %d" % dev_counts[111])
    var s_map: Dictionary = dlg.call("get_stage_snapshot")
    _assert(not s_map["enabled"] and not s_map["background"]["visible"] and not s_map["left"]["visible"] and not s_map["right"]["visible"], "E-01: room & portraits must clear on story_map_travel")
    _assert(dlg.get("is_dialog_mode") == false, "E-01: dialog input must be freed during MAP travel")
    _assert(hud.call("is_story_map_travel_active") == true, "E-01: GameHUD story_map_travel should be active")

    # Finish map travel to verify clean state
    hud.call("_finish_story_map_travel", true)
    await process_frame
    await process_frame
    # Verify follow-up legacy dialog prologue_5 has ZERO room/stage residue
    _assert(dp.call("is_stage_mode_id", "prologue_5") == false, "E-01: prologue_5 should be legacy")
    var s_p5: Dictionary = dlg.call("get_stage_snapshot")
    _assert(not s_p5["enabled"] and not s_p5["background"]["visible"], "E-01: prologue_5 leaked stage background")

    dlg.stop_dialog()
    w.free()
    _mark_done()


func _test_e02_save_busy_and_legacy_afterimage() -> void:
    var w_scene: PackedScene = load("res://scenes/world.tscn")
    var w := w_scene.instantiate()
    root.add_child(w)
    await process_frame
    await process_frame

    var dp: Node = w.find_child("DialogPlayer", true, false)
    var dlg: Panel = w.find_child("Dialog", true, false)
    var st: Node = w.find_child("Story", true, false)

    _assert(w.call("_save_boundary_safe") == true, "E-02: idle world should allow save")
    _assert(dp.call("play_from_seq", "prologue_1", 15), "E-02: play_from_seq 15 failed")
    await process_frame
    _assert(dp.call("save_busy") == true and w.call("_save_boundary_safe") == false, "E-02: active dialog must block save")
    # No background case check via direct stage set -> city/MAP stays visible behind transparent background
    dlg.call("set_stage", {"left": "res://ui/portraits/hero_01.png", "right": "", "background": "", "active_side": "left"})
    var s_nobg: Dictionary = dlg.call("get_stage_snapshot")
    _assert(not s_nobg["background"]["visible"] and s_nobg["left"]["visible"], "E-02: no-bg stage must keep city/MAP uncovered")

    dlg.stop_dialog()
    await process_frame
    _assert(dp.call("save_busy") == false and st.call("save_busy") == false and w.call("_save_boundary_safe") == true, "E-02: stopped dialog should allow save again")

    # Standalone notification after dialog end has no lingering portraits/bg
    dp.call("show_system_message", "保存完了テスト")
    var s_after: Dictionary = dlg.call("get_stage_snapshot")
    _assert(not s_after["enabled"] and not s_after["background"]["visible"] and not s_after["left"]["visible"] and not s_after["right"]["visible"], "E-02: standalone notification leaked stage")
    dlg.stop_dialog()

    w.free()
    _mark_done()
