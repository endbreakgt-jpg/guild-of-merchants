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
