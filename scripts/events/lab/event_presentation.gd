extends Control
## EV-1b / EV-1c-1 再利用可能な独立イベント表示部品 (EventPresentation)
##
## 責務:
## - Runner.get_view().view と line_index のみを受け取り、背景・左右立ち絵（または旧単一立ち絵）・
##   話者・本文・選択肢・結果・実適用効果を描画する。
## - 抽選・条件評価・効果適用・Runner/Mock参照・ネタバレ診断表示を一切行わない。
## - 操作意図はシグナル（line_advance_requested / intro_confirm_requested / choice_selected / result_ack_requested）で通知する。
## - 連打・長押し・重複signal・描画直後同一フレーム入力・ESC/外側クリックによる進行を防止する。

const Formatter = preload("res://scripts/events/lab/event_effect_formatter.gd")
const DialogStage = preload("res://scripts/events/event_dialog_stage.gd")

const ACTIVE_MODULATE := Color(1.0, 1.0, 1.0, 1.0)
const INACTIVE_MODULATE := Color(0.60, 0.60, 0.60, 1.0)

signal line_advance_requested(target_phase: String, next_line_index: int)
signal intro_confirm_requested
signal choice_selected(choice_id: String)
signal result_ack_requested
signal portrait_warning(path: String, reason: String)
signal stage_image_warning(slot: String, path: String, reason: String)

var _current_view: Dictionary = {"phase": "idle"}
var _line_index: int = 0
var _action_submitted: bool = false
var _last_render_frame: int = -1
var _last_warned_portrait_key: String = ""
var _warned_stage_keys: Dictionary = {}

# ステージ表示状態追跡（スナップショット用・再描画レイアウト用）
var _stage_active: bool = false
var _stage_active_side: String = "none"
var _stage_bg_path: String = ""
var _stage_bg_fallback: bool = false
var _stage_left_path: String = ""
var _stage_left_fallback_vis: bool = false
var _stage_left_fallback_txt: String = ""
var _stage_right_path: String = ""
var _stage_right_fallback_vis: bool = false
var _stage_right_fallback_txt: String = ""

var _dimmer: ColorRect

# 拡張ステージ用ノード
var _stage_bg_clip: Control
var _stage_background: TextureRect
var _stage_portraits_layer: Control
var _left_slot: Control
var _left_portrait: TextureRect
var _left_fallback_box: Panel
var _left_fallback_lbl: Label
var _right_slot: Control
var _right_portrait: TextureRect
var _right_fallback_box: Panel
var _right_fallback_lbl: Label

# 旧5列互換用単一立ち絵ノード
var _portrait_frame: PanelContainer
var _portrait_rect: TextureRect
var _portrait_fallback: Label

# 会話ウィンドウ
var _window_panel: PanelContainer
var _phase_badge: Label
var _speaker_label: Label
var _body_text: RichTextLabel
var _choices_scroll: ScrollContainer
var _choices_box: VBoxContainer
var _effects_panel: PanelContainer
var _effects_title: Label
var _effects_box: VBoxContainer
var _action_button: Button
var _choice_buttons: Array[Button] = []


func _ready() -> void:
    _ensure_ui()
    clear_presentation()


func clear_presentation() -> void:
    _ensure_ui()
    _current_view = {"phase": "idle"}
    _line_index = 0
    _action_submitted = false
    _last_warned_portrait_key = ""
    _warned_stage_keys.clear()
    _choice_buttons.clear()
    _dimmer.visible = false
    _window_panel.visible = false
    _clear_legacy_portrait()
    _clear_stage_visuals()
    _clear_effects_box()
    _action_button.visible = false
    _action_button.disabled = true
    _action_button.text = ""
    visible = false


## view辞書（Runner.get_view().view）と表示行indexを受け取って描画する（副作用なし）。
func present_view(view: Dictionary, line_index: int = 0) -> void:
    _ensure_ui()
    var prev_phase := String(_current_view.get("phase", "idle"))
    var prev_instance := String(_current_view.get("instance_id", ""))
    var next_phase := String(view.get("phase", "idle"))
    var next_instance := String(view.get("instance_id", ""))

    _current_view = view.duplicate(true)
    _action_submitted = false
    if prev_phase != next_phase or prev_instance != next_instance or _line_index != line_index:
        _last_render_frame = Engine.get_process_frames()
    _line_index = max(0, line_index)

    if next_phase == "idle" or next_phase == "completed" or next_phase == "effect_pending":
        _dimmer.visible = false
        _window_panel.visible = false
        _clear_legacy_portrait()
        _clear_stage_visuals()
        _clear_choices()
        _clear_effects_box()
        _action_button.visible = false
        _action_button.disabled = true
        _action_button.text = ""
        visible = false
        return

    visible = true
    _dimmer.visible = true
    _window_panel.visible = true

    match next_phase:
        "intro_pending":
            _render_intro_pending()
        "choice_pending":
            _render_choice_pending()
        "result_pending":
            _render_result_pending()
        _:
            clear_presentation()


func get_rendered_snapshot() -> Dictionary:
    _ensure_ui()
    var choices_texts: Array[String] = []
    for btn in _choice_buttons:
        choices_texts.append(btn.text)
    var effect_texts: Array[String] = []
    for child in _effects_box.get_children():
        if child is Label:
            effect_texts.append((child as Label).text)
    return {
        "visible": visible,
        "phase": String(_current_view.get("phase", "idle")),
        "line_index": _line_index,
        "speaker": _speaker_label.text,
        "body": _body_text.text,
        "portrait_visible": _portrait_rect.visible,
        "portrait_has_texture": _portrait_rect.texture != null,
        "portrait_fallback_visible": _portrait_fallback.visible,
        "portrait_fallback_text": _portrait_fallback.text,
        "choices_visible": _choices_scroll.visible,
        "choices_texts": choices_texts,
        "effects_visible": _effects_panel.visible,
        "effects_texts": effect_texts,
        "action_visible": _action_button.visible,
        "action_text": _action_button.text,
        "action_disabled": _action_button.disabled,
        "stage": {
            "enabled": _stage_active,
            "active_side": _stage_active_side,
            "background": {
                "path": _stage_bg_path,
                "visible": _stage_background.visible,
                "has_texture": _stage_background.texture != null,
                "fallback": _stage_bg_fallback,
            },
            "left": {
                "path": _stage_left_path,
                "visible": _left_portrait.visible,
                "has_texture": _left_portrait.texture != null,
                "fallback_visible": _stage_left_fallback_vis,
                "fallback_text": _stage_left_fallback_txt,
                "modulate": _left_portrait.modulate,
            },
            "right": {
                "path": _stage_right_path,
                "visible": _right_portrait.visible,
                "has_texture": _right_portrait.texture != null,
                "fallback_visible": _stage_right_fallback_vis,
                "fallback_text": _stage_right_fallback_txt,
                "modulate": _right_portrait.modulate,
            },
        },
    }


## 試験・プログラム操作用: 現在表示中の主操作ボタン（次へ／閉じる）を押下する。
func trigger_primary_action() -> void:
    _on_action_pressed()


## 試験・プログラム操作用: 表示中の選択肢ボタンをインデックス指定で押下する。
func trigger_choice_by_index(idx: int) -> void:
    if idx < 0 or idx >= _choice_buttons.size():
        return
    var btn := _choice_buttons[idx]
    if btn.disabled:
        return
    var cid := String(btn.get_meta("choice_id", ""))
    _on_choice_pressed(cid)


func _unhandled_input(event: InputEvent) -> void:
    if not visible:
        return
    if event.is_action_pressed("ui_cancel"):
        # ESCでの無償キャンセル・再抽選を禁止
        get_viewport().set_input_as_handled()
        return
    if event is InputEventKey:
        var ke := event as InputEventKey
        if ke.is_echo():
            get_viewport().set_input_as_handled()


func _render_intro_pending() -> void:
    var lines: Array = _current_view.get("intro_lines", [])
    _clear_choices()
    _choices_scroll.visible = false
    _clear_effects_box()

    if lines.is_empty():
        _phase_badge.text = "状況"
        _speaker_label.text = ""
        _body_text.text = ""
        _clear_legacy_portrait()
        _clear_stage_visuals()
        _action_button.visible = true
        _action_button.disabled = false
        _action_button.text = "次へ"
        return

    var idx: int = clamp(_line_index, 0, lines.size() - 1)
    _line_index = idx
    var line: Dictionary = lines[idx]
    _phase_badge.text = "状況 (%d / %d)" % [idx + 1, lines.size()]
    _apply_dialog_line(line)

    _action_button.visible = true
    _action_button.disabled = false
    if idx < lines.size() - 1:
        _action_button.text = "次へ (%d/%d)" % [idx + 1, lines.size()]
    else:
        _action_button.text = "次へ"


func _render_choice_pending() -> void:
    var intro_lines: Array = _current_view.get("intro_lines", [])
    _clear_effects_box()
    _action_button.visible = false
    _action_button.disabled = true
    _action_button.text = ""

    if not intro_lines.is_empty():
        var last_line: Dictionary = intro_lines[intro_lines.size() - 1]
        _apply_dialog_line(last_line)
    else:
        _speaker_label.text = ""
        _body_text.text = ""
        _clear_legacy_portrait()
        _clear_stage_visuals()

    _phase_badge.text = "選択待ち"
    _clear_choices()
    _choices_scroll.visible = true

    var choices: Array = _current_view.get("choices", [])
    for ch in choices:
        var cid := String(ch.get("id", ""))
        var lbl := String(ch.get("label", ""))
        var btn := Button.new()
        btn.text = lbl
        btn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
        btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        btn.custom_minimum_size = Vector2(0, 36)
        btn.set_meta("choice_id", cid)
        btn.pressed.connect(_on_choice_pressed.bind(cid), CONNECT_ONE_SHOT)
        _choices_box.add_child(btn)
        _choice_buttons.append(btn)

    # 状況->選択切替直後に前操作のフォーカスが残って連打誤爆しないようフォーカスを逃がす
    call_deferred("_clear_button_focus")


func _render_result_pending() -> void:
    _clear_choices()
    _choices_scroll.visible = false

    var status := String(_current_view.get("effect_status", ""))
    if status == "rejected":
        _phase_badge.text = "結果（適用失敗）"
        _speaker_label.text = ""
        _clear_legacy_portrait()
        _clear_stage_visuals()
        var reason := String(_current_view.get("reason", ""))
        _body_text.text = "効果を適用できませんでした（試験）\n理由: %s" % reason
        _render_effects_box(["適用なし"])
        _action_button.visible = true
        _action_button.disabled = false
        _action_button.text = "閉じる / 確認"
        return

    var lines: Array = _current_view.get("result_lines", [])
    var applied_effects: Array = _current_view.get("applied_effects", [])
    if lines.is_empty():
        _phase_badge.text = "結果"
        _speaker_label.text = ""
        _body_text.text = ""
        _clear_legacy_portrait()
        _clear_stage_visuals()
        _render_effects_box(Formatter.format_effects_list(applied_effects))
        _action_button.visible = true
        _action_button.disabled = false
        _action_button.text = "閉じる / 確認"
        return

    var idx: int = clamp(_line_index, 0, lines.size() - 1)
    _line_index = idx
    var line: Dictionary = lines[idx]
    _phase_badge.text = "結果 (%d / %d)" % [idx + 1, lines.size()]
    _apply_dialog_line(line)

    _action_button.visible = true
    _action_button.disabled = false
    if idx < lines.size() - 1:
        _clear_effects_box()
        _action_button.text = "次へ (%d/%d)" % [idx + 1, lines.size()]
    else:
        _render_effects_box(Formatter.format_effects_list(applied_effects))
        _action_button.text = "閉じる / 確認"


func _apply_dialog_line(line: Dictionary) -> void:
    # 空話者は空文字列に上書きし、前行の名前を絶対に残さない
    _speaker_label.text = String(line.get("speaker", ""))
    _body_text.text = String(line.get("text", ""))
    _body_text.scroll_to_line(0)

    if line.has("stage") and typeof(line["stage"]) == TYPE_DICTIONARY:
        _clear_legacy_portrait()
        _apply_stage(line["stage"] as Dictionary)
    else:
        _clear_stage_visuals()
        _apply_legacy_portrait(String(line.get("portrait", "")))


func _clear_legacy_portrait() -> void:
    _portrait_frame.visible = false
    _portrait_rect.texture = null
    _portrait_rect.visible = false
    _portrait_fallback.visible = false
    _portrait_fallback.text = ""


func _clear_stage_visuals() -> void:
    _stage_active = false
    _stage_active_side = "none"
    _stage_bg_path = ""
    _stage_bg_fallback = false
    _stage_left_path = ""
    _stage_left_fallback_vis = false
    _stage_left_fallback_txt = ""
    _stage_right_path = ""
    _stage_right_fallback_vis = false
    _stage_right_fallback_txt = ""

    _stage_bg_clip.visible = false
    _stage_background.texture = null
    _stage_background.visible = false
    _stage_portraits_layer.visible = false
    _left_portrait.texture = null
    _left_portrait.visible = false
    _left_portrait.modulate = ACTIVE_MODULATE
    _left_fallback_box.visible = false
    _left_fallback_lbl.text = ""
    _right_portrait.texture = null
    _right_portrait.visible = false
    _right_portrait.modulate = ACTIVE_MODULATE
    _right_fallback_box.visible = false
    _right_fallback_lbl.text = ""


func _apply_stage(stage: Dictionary) -> void:
    _stage_active = true
    var act := String(stage.get("active_side", "none"))
    if act != "left" and act != "right":
        act = "none"
    _stage_active_side = act

    var bg_path := String(stage.get("background", ""))
    var left_path := String(stage.get("left", ""))
    var right_path := String(stage.get("right", ""))

    # 1. 背景処理
    _stage_bg_path = bg_path
    _stage_bg_fallback = false
    if bg_path == "":
        _stage_bg_clip.visible = false
        _stage_background.texture = null
        _stage_background.visible = false
    else:
        var bg_res := _load_safe_texture(bg_path, true)
        if bg_res.ok:
            _stage_bg_clip.visible = true
            _stage_background.texture = bg_res.texture
            _stage_background.visible = true
        else:
            _stage_bg_clip.visible = false
            _stage_background.texture = null
            _stage_background.visible = false
            _stage_bg_fallback = true
            _emit_stage_warning_once("background", bg_path, String(bg_res.reason))

    # 2. 左右立ち絵（透明空き枠、非交換、縦横比保持、下辺揃え）
    _stage_portraits_layer.visible = true
    var left_mod := ACTIVE_MODULATE if (act == "left" or act == "none") else INACTIVE_MODULATE
    var right_mod := ACTIVE_MODULATE if (act == "right" or act == "none") else INACTIVE_MODULATE

    _apply_stage_portrait_slot("left", left_path, left_mod)
    _apply_stage_portrait_slot("right", right_path, right_mod)
    call_deferred("_layout_stage_portraits")


func _apply_stage_portrait_slot(slot: String, path: String, mod: Color) -> void:
    var rect: TextureRect = _left_portrait if slot == "left" else _right_portrait
    var fb_box: Panel = _left_fallback_box if slot == "left" else _right_fallback_box
    var fb_lbl: Label = _left_fallback_lbl if slot == "left" else _right_fallback_lbl

    if slot == "left":
        _stage_left_path = path
    else:
        _stage_right_path = path

    if path == "":
        rect.texture = null
        rect.visible = false
        rect.modulate = ACTIVE_MODULATE
        fb_box.visible = false
        fb_lbl.text = ""
        if slot == "left":
            _stage_left_fallback_vis = false
            _stage_left_fallback_txt = ""
        else:
            _stage_right_fallback_vis = false
            _stage_right_fallback_txt = ""
        return

    var res := _load_safe_texture(path, true)
    if res.ok:
        rect.texture = res.texture
        rect.visible = true
        rect.modulate = mod
        fb_box.visible = false
        fb_lbl.text = ""
        if slot == "left":
            _stage_left_fallback_vis = false
            _stage_left_fallback_txt = ""
        else:
            _stage_right_fallback_vis = false
            _stage_right_fallback_txt = ""
    else:
        rect.texture = null
        rect.visible = false
        rect.modulate = mod
        var fb_txt := "画像なし\n%s" % path.get_file()
        fb_lbl.text = fb_txt
        fb_box.visible = true
        if slot == "left":
            _stage_left_fallback_vis = true
            _stage_left_fallback_txt = fb_txt
        else:
            _stage_right_fallback_vis = true
            _stage_right_fallback_txt = fb_txt
        _emit_stage_warning_once(slot, path, String(res.reason))


func _layout_stage_portraits() -> void:
    if not _stage_active:
        return
    _layout_single_portrait(_left_slot, _left_portrait)
    _layout_single_portrait(_right_slot, _right_portrait)
    _layout_fallback_boxes()


func _layout_single_portrait(slot_ctrl: Control, rect: TextureRect) -> void:
    if slot_ctrl == null:
        return
    var slot_size: Vector2 = slot_ctrl.size
    if slot_size.x <= 1.0 or slot_size.y <= 1.0:
        return

    if rect.visible and rect.texture != null:
        var tex_size: Vector2 = rect.texture.get_size()
        if tex_size.x > 0.0 and tex_size.y > 0.0:
            # 拡大引伸しなし・縦横比保持 contain・下辺揃え・左右中央寄せ
            var scale_factor: float = min(1.0, min(slot_size.x / tex_size.x, slot_size.y / tex_size.y))
            var draw_w: float = tex_size.x * scale_factor
            var draw_h: float = tex_size.y * scale_factor
            var pos_x: float = (slot_size.x - draw_w) * 0.5
            var pos_y: float = slot_size.y - draw_h
            rect.position = Vector2(pos_x, pos_y)
            rect.size = Vector2(draw_w, draw_h)


func _layout_fallback_boxes() -> void:
    if _left_slot == null or _right_slot == null:
        return
    var left_sz: Vector2 = _left_slot.size
    var right_sz: Vector2 = _right_slot.size
    if left_sz.x <= 1.0 or left_sz.y <= 1.0 or right_sz.x <= 1.0 or right_sz.y <= 1.0:
        return
    if not _left_fallback_box.visible and not _right_fallback_box.visible:
        return

    var ref_w: float = min(left_sz.x, right_sz.x)
    var ref_h: float = min(left_sz.y, right_sz.y)
    var fb_w: float = clamp(ref_w * 0.52, 160.0, min(260.0, max(120.0, ref_w - 16.0)))
    var inner_w: float = max(80.0, fb_w - 16.0)
    var need_h: float = 84.0
    if _left_fallback_box.visible:
        need_h = max(need_h, _measure_fallback_text_height(_left_fallback_lbl, inner_w))
    if _right_fallback_box.visible:
        need_h = max(need_h, _measure_fallback_text_height(_right_fallback_lbl, inner_w))

    var max_fb_h: float = max(64.0, min(148.0, ref_h - 16.0))
    var fb_h: float = clamp(need_h, 64.0, max_fb_h)
    var fb_y: float = max(8.0, (ref_h - fb_h) * 0.5)

    if _left_fallback_box.visible:
        _left_fallback_box.custom_minimum_size = Vector2.ZERO
        _left_fallback_box.size = Vector2(fb_w, fb_h)
        _left_fallback_box.position = Vector2((left_sz.x - fb_w) * 0.5, fb_y)
    if _right_fallback_box.visible:
        _right_fallback_box.custom_minimum_size = Vector2.ZERO
        _right_fallback_box.size = Vector2(fb_w, fb_h)
        _right_fallback_box.position = Vector2((right_sz.x - fb_w) * 0.5, fb_y)


static func _measure_fallback_text_height(lbl: Label, inner_w: float) -> float:
    if lbl == null:
        return 84.0
    var font: Font = lbl.get_theme_font("font")
    var fsize: int = lbl.get_theme_font_size("font_size")
    if font != null and fsize > 0:
        var msz: Vector2 = font.get_multiline_string_size(lbl.text, HORIZONTAL_ALIGNMENT_CENTER, inner_w, fsize)
        return msz.y + 24.0
    var lines_cnt: int = max(2, lbl.text.split("\n").size())
    return float(lines_cnt * 20 + 24)


func _apply_legacy_portrait(path: String) -> void:
    if path == "":
        _clear_legacy_portrait()
        return

    _portrait_frame.visible = true
    if not path.begins_with("res://") or path.find("..") >= 0 or path.find("\\") >= 0:
        _set_missing_legacy_portrait(path, "invalid_scheme")
        return

    var res := _load_safe_texture(path, false)
    if res.ok:
        _portrait_rect.texture = res.texture
        _portrait_rect.visible = true
        _portrait_fallback.visible = false
        _portrait_fallback.text = ""
    else:
        _set_missing_legacy_portrait(path, String(res.reason))


func _set_missing_legacy_portrait(path: String, reason: String) -> void:
    _portrait_rect.texture = null
    _portrait_rect.visible = false
    _portrait_fallback.visible = true
    _portrait_fallback.text = "画像なし\n%s" % path.get_file()
    _emit_portrait_warning_once(path, reason)


func _emit_portrait_warning_once(path: String, reason: String) -> void:
    var key := "%s|%s|%d|%s" % [String(_current_view.get("instance_id", "")), String(_current_view.get("phase", "")), _line_index, path]
    if _last_warned_portrait_key == key:
        return
    _last_warned_portrait_key = key
    portrait_warning.emit(path, reason)


func _emit_stage_warning_once(slot: String, path: String, reason: String) -> void:
    var key := "%s|%s|%d|%s|%s|%s" % [
        String(_current_view.get("instance_id", "")),
        String(_current_view.get("phase", "")),
        _line_index,
        slot,
        path,
        reason,
    ]
    if _warned_stage_keys.has(key):
        return
    _warned_stage_keys[key] = true
    stage_image_warning.emit(slot, path, reason)


func _load_safe_texture(path: String, strict_stage_rule: bool) -> Dictionary:
    if strict_stage_rule:
        if not DialogStage.is_safe_stage_image_res_path(path):
            return {"ok": false, "texture": null, "reason": "invalid_stage_path"}
    else:
        if not _is_safe_legacy_res_path(path):
            return {"ok": false, "texture": null, "reason": "invalid_scheme"}

    var exists_disk := FileAccess.file_exists(path)
    var exists_res := ResourceLoader.exists(path)
    if not exists_disk and not exists_res:
        return {"ok": false, "texture": null, "reason": "resource_not_found"}

    var tex: Texture2D = null
    if exists_disk:
        tex = _try_decode_image_file(path, not strict_stage_rule)

    if tex == null and exists_res:
        var lower := path.to_lower()
        var is_raw_bitmap_ext := lower.ends_with(".png") or lower.ends_with(".webp") or lower.ends_with(".jpg") or lower.ends_with(".jpeg")
        if strict_stage_rule:
            # 拡張ステージ: 許可拡張子かつディスク上の非画像破損ファイルでない場合のみ ResourceLoader を試行
            if is_raw_bitmap_ext and not exists_disk:
                var res_s: Resource = ResourceLoader.load(path, "Texture2D")
                if res_s is Texture2D:
                    tex = res_s as Texture2D
        else:
            # 旧5列互換: 安全な既存 Texture2D (.tres/.res/他Texture2Dリソース/インポート済アセット等) の読込経路を維持
            # ただしディスク上に破損した生画像ファイル (.png/.webp/.jpg/.jpeg) がある場合は不要なC++エラーを回避
            if (not exists_disk or not is_raw_bitmap_ext) and ResourceLoader.exists(path, "Texture2D"):
                var res_l: Resource = ResourceLoader.load(path, "Texture2D")
                if res_l is Texture2D:
                    tex = res_l as Texture2D

    if tex != null:
        return {"ok": true, "texture": tex, "reason": ""}
    return {"ok": false, "texture": null, "reason": "not_texture2d"}


static func _is_safe_legacy_res_path(path: String) -> bool:
    if path == "" or path.strip_edges() != path:
        return false
    for i in path.length():
        var code: int = path.unicode_at(i)
        if code < 32 or code == 127:
            return false
    if not path.begins_with("res://") or path.find("..") >= 0 or path.find("\\") >= 0:
        return false
    var rel := path.substr(6)
    if rel == "" or rel.begins_with("/") or rel.ends_with("/") or rel.find("//") >= 0:
        return false
    return true


static func _try_decode_image_file(path: String, allow_extra_legacy_formats: bool = false) -> Texture2D:
    var f := FileAccess.open(path, FileAccess.READ)
    if f == null:
        return null
    var buf: PackedByteArray = f.get_buffer(f.get_length())
    f.close()
    if buf.size() < 4:
        return null

    var img := Image.new()
    var err := ERR_INVALID_DATA
    # ヘッダ検証を行ってからデコードすることで非画像ファイル読込時の余計なエンジンエラー出力を抑止
    if buf.size() >= 8 and buf[0] == 0x89 and buf[1] == 0x50 and buf[2] == 0x4E and buf[3] == 0x47 and buf[4] == 0x0D and buf[5] == 0x0A and buf[6] == 0x1A and buf[7] == 0x0A:
        err = img.load_png_from_buffer(buf)
    elif buf.size() >= 3 and buf[0] == 0xFF and buf[1] == 0xD8 and buf[2] == 0xFF:
        err = img.load_jpg_from_buffer(buf)
    elif buf.size() >= 12 and buf[0] == 0x52 and buf[1] == 0x49 and buf[2] == 0x46 and buf[3] == 0x46 and buf[8] == 0x57 and buf[9] == 0x45 and buf[10] == 0x42 and buf[11] == 0x50:
        err = img.load_webp_from_buffer(buf)
    elif allow_extra_legacy_formats:
        var lower := path.to_lower()
        if lower.ends_with(".svg"):
            var head_txt := buf.slice(0, min(buf.size(), 256)).get_string_from_utf8().to_lower()
            if head_txt.find("<svg") >= 0 or head_txt.find("<?xml") >= 0:
                err = img.load_svg_from_buffer(buf)
        elif lower.ends_with(".bmp") and buf.size() >= 2 and buf[0] == 0x42 and buf[1] == 0x4D:
            err = img.load_bmp_from_buffer(buf)
        elif lower.ends_with(".tga"):
            err = img.load_tga_from_buffer(buf)
        else:
            return null
    else:
        return null

    if err == OK and not img.is_empty():
        return ImageTexture.create_from_image(img)
    return null


func _clear_effects_box() -> void:
    _effects_panel.visible = false
    for c in _effects_box.get_children():
        c.queue_free()
        _effects_box.remove_child(c)


func _render_effects_box(items: Array[String]) -> void:
    _clear_effects_box()
    for txt in items:
        var lbl := Label.new()
        lbl.text = "・" + txt
        lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        _effects_box.add_child(lbl)
    _effects_panel.visible = true


func _clear_choices() -> void:
    _choice_buttons.clear()
    for c in _choices_box.get_children():
        c.queue_free()
        _choices_box.remove_child(c)


func _clear_button_focus() -> void:
    var f := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
    if f != null and (f == _action_button or _choice_buttons.has(f)):
        f.release_focus()


func _on_action_pressed() -> void:
    if _action_submitted:
        return
    if _last_render_frame == Engine.get_process_frames() and DisplayServer.get_name() != "headless":
        return
    var phase := String(_current_view.get("phase", "idle"))
    if phase == "intro_pending":
        var lines: Array = _current_view.get("intro_lines", [])
        if _line_index < lines.size() - 1:
            _action_submitted = true
            _action_button.disabled = true
            line_advance_requested.emit("intro_pending", _line_index + 1)
        else:
            _action_submitted = true
            _action_button.disabled = true
            intro_confirm_requested.emit()
    elif phase == "result_pending":
        var status := String(_current_view.get("effect_status", ""))
        var lines: Array = _current_view.get("result_lines", [])
        if status != "rejected" and _line_index < lines.size() - 1:
            _action_submitted = true
            _action_button.disabled = true
            line_advance_requested.emit("result_pending", _line_index + 1)
        else:
            _action_submitted = true
            _action_button.disabled = true
            result_ack_requested.emit()


func _on_choice_pressed(choice_id: String) -> void:
    if _action_submitted:
        return
    if _last_render_frame == Engine.get_process_frames() and DisplayServer.get_name() != "headless":
        return
    if String(_current_view.get("phase", "")) != "choice_pending":
        return
    _action_submitted = true
    for btn in _choice_buttons:
        btn.disabled = true
    choice_selected.emit(choice_id)


func _ensure_ui() -> void:
    if _window_panel != null:
        return

    set_anchors_preset(Control.PRESET_FULL_RECT)
    mouse_filter = Control.MOUSE_FILTER_STOP

    var font_reg: Font = _load_jp_font()
    if font_reg != null:
        var th := Theme.new()
        th.default_font = font_reg
        th.default_font_size = 16
        theme = th

    # レイヤー1: 暗幕（外側クリックによる無償キャンセルを防止）
    _dimmer = ColorRect.new()
    _dimmer.name = "Dimmer"
    _dimmer.color = Color(0.0, 0.0, 0.0, 0.45)
    _dimmer.set_anchors_preset(Control.PRESET_FULL_RECT)
    _dimmer.mouse_filter = Control.MOUSE_FILTER_STOP
    add_child(_dimmer)

    # レイヤー2: 背景画像（表示部品領域内、アスペクト保持 cover / 中央クロップ、はみ出し防止）
    _stage_bg_clip = Control.new()
    _stage_bg_clip.name = "StageBackgroundClip"
    _stage_bg_clip.set_anchors_preset(Control.PRESET_FULL_RECT)
    _stage_bg_clip.clip_contents = true
    _stage_bg_clip.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _stage_bg_clip.visible = false
    add_child(_stage_bg_clip)

    _stage_background = TextureRect.new()
    _stage_background.name = "StageBackground"
    _stage_background.set_anchors_preset(Control.PRESET_FULL_RECT)
    _stage_background.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
    _stage_background.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
    _stage_background.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _stage_background.visible = false
    _stage_bg_clip.add_child(_stage_background)

    # レイヤー3: 拡張ステージ左右立ち絵（会話窓上域、下辺揃え、左右分割・非重複、空き枠は完全透明）
    _stage_portraits_layer = Control.new()
    _stage_portraits_layer.name = "StagePortraitsLayer"
    _stage_portraits_layer.anchor_left = 0.02
    _stage_portraits_layer.anchor_top = 0.02
    _stage_portraits_layer.anchor_right = 0.98
    _stage_portraits_layer.anchor_bottom = 0.46
    _stage_portraits_layer.clip_contents = true
    _stage_portraits_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _stage_portraits_layer.visible = false
    add_child(_stage_portraits_layer)

    var fbsb := StyleBoxFlat.new()
    fbsb.bg_color = Color(0.10, 0.11, 0.14, 0.88)
    fbsb.border_color = Color(0.45, 0.48, 0.55)
    fbsb.set_border_width_all(1)
    fbsb.set_corner_radius_all(4)
    fbsb.set_content_margin_all(6)

    _left_slot = Control.new()
    _left_slot.name = "LeftSlot"
    _left_slot.anchor_left = 0.0
    _left_slot.anchor_top = 0.0
    _left_slot.anchor_right = 0.485
    _left_slot.anchor_bottom = 1.0
    _left_slot.clip_contents = true
    _left_slot.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _left_slot.resized.connect(_layout_stage_portraits)
    _stage_portraits_layer.add_child(_left_slot)

    _left_portrait = TextureRect.new()
    _left_portrait.name = "LeftPortrait"
    _left_portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
    _left_portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT
    _left_portrait.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _left_portrait.visible = false
    _left_slot.add_child(_left_portrait)

    _left_fallback_box = Panel.new()
    _left_fallback_box.name = "LeftFallback"
    _left_fallback_box.add_theme_stylebox_override("panel", fbsb)
    _left_fallback_box.clip_contents = true
    _left_fallback_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _left_fallback_box.visible = false
    _left_slot.add_child(_left_fallback_box)

    _left_fallback_lbl = Label.new()
    _left_fallback_lbl.set_anchors_preset(Control.PRESET_FULL_RECT)
    _left_fallback_lbl.offset_left = 8.0
    _left_fallback_lbl.offset_top = 6.0
    _left_fallback_lbl.offset_right = -8.0
    _left_fallback_lbl.offset_bottom = -6.0
    _left_fallback_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    _left_fallback_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    _left_fallback_lbl.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
    _left_fallback_lbl.clip_text = true
    _left_fallback_lbl.add_theme_font_size_override("font_size", 13)
    _left_fallback_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _left_fallback_box.add_child(_left_fallback_lbl)

    _right_slot = Control.new()
    _right_slot.name = "RightSlot"
    _right_slot.anchor_left = 0.515
    _right_slot.anchor_top = 0.0
    _right_slot.anchor_right = 1.0
    _right_slot.anchor_bottom = 1.0
    _right_slot.clip_contents = true
    _right_slot.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _right_slot.resized.connect(_layout_stage_portraits)
    _stage_portraits_layer.add_child(_right_slot)

    _right_portrait = TextureRect.new()
    _right_portrait.name = "RightPortrait"
    _right_portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
    _right_portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT
    _right_portrait.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _right_portrait.visible = false
    _right_slot.add_child(_right_portrait)

    _right_fallback_box = Panel.new()
    _right_fallback_box.name = "RightFallback"
    _right_fallback_box.add_theme_stylebox_override("panel", fbsb)
    _right_fallback_box.clip_contents = true
    _right_fallback_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _right_fallback_box.visible = false
    _right_slot.add_child(_right_fallback_box)

    _right_fallback_lbl = Label.new()
    _right_fallback_lbl.set_anchors_preset(Control.PRESET_FULL_RECT)
    _right_fallback_lbl.offset_left = 8.0
    _right_fallback_lbl.offset_top = 6.0
    _right_fallback_lbl.offset_right = -8.0
    _right_fallback_lbl.offset_bottom = -6.0
    _right_fallback_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    _right_fallback_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    _right_fallback_lbl.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
    _right_fallback_lbl.clip_text = true
    _right_fallback_lbl.add_theme_font_size_override("font_size", 13)
    _right_fallback_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _right_fallback_box.add_child(_right_fallback_lbl)

    # レイヤー4: 旧5列互換用単一立ち絵枠（中央上部〜左寄り）
    _portrait_frame = PanelContainer.new()
    _portrait_frame.name = "PortraitFrame"
    _portrait_frame.anchor_left = 0.04
    _portrait_frame.anchor_top = 0.04
    _portrait_frame.anchor_right = 0.34
    _portrait_frame.anchor_bottom = 0.44
    _portrait_frame.mouse_filter = Control.MOUSE_FILTER_STOP
    var psb := StyleBoxFlat.new()
    psb.bg_color = Color(0.10, 0.11, 0.14, 0.90)
    psb.border_color = Color(0.45, 0.48, 0.55)
    psb.set_border_width_all(2)
    psb.set_corner_radius_all(6)
    _portrait_frame.add_theme_stylebox_override("panel", psb)
    add_child(_portrait_frame)

    _portrait_rect = TextureRect.new()
    _portrait_rect.name = "Portrait"
    _portrait_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
    _portrait_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
    _portrait_rect.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _portrait_rect.size_flags_vertical = Control.SIZE_EXPAND_FILL
    _portrait_frame.add_child(_portrait_rect)

    _portrait_fallback = Label.new()
    _portrait_fallback.name = "PortraitFallback"
    _portrait_fallback.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    _portrait_fallback.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    _portrait_fallback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    _portrait_fallback.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _portrait_fallback.size_flags_vertical = Control.SIZE_EXPAND_FILL
    _portrait_frame.add_child(_portrait_fallback)

    # レイヤー5（最前面）: メイン会話／選択／結果ウィンドウ（720p/1080p両方でスクロールとボタン視認性を確保）
    _window_panel = PanelContainer.new()
    _window_panel.name = "EventWindow"
    _window_panel.anchor_left = 0.03
    _window_panel.anchor_right = 0.97
    _window_panel.anchor_top = 0.46
    _window_panel.anchor_bottom = 0.98
    _window_panel.mouse_filter = Control.MOUSE_FILTER_STOP
    var wsb := StyleBoxFlat.new()
    wsb.bg_color = Color(0.08, 0.09, 0.11, 0.94)
    wsb.border_color = Color(0.55, 0.50, 0.36)
    wsb.set_border_width_all(2)
    wsb.set_corner_radius_all(8)
    wsb.set_content_margin_all(12)
    _window_panel.add_theme_stylebox_override("panel", wsb)
    add_child(_window_panel)

    var vbox := VBoxContainer.new()
    vbox.name = "Layout"
    vbox.add_theme_constant_override("separation", 6)
    vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
    _window_panel.add_child(vbox)

    var header := HBoxContainer.new()
    header.name = "Header"
    header.add_theme_constant_override("separation", 12)
    vbox.add_child(header)

    _speaker_label = Label.new()
    _speaker_label.name = "SpeakerLabel"
    _speaker_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _speaker_label.add_theme_color_override("font_color", Color(0.98, 0.88, 0.62))
    _speaker_label.add_theme_font_size_override("font_size", 18)
    header.add_child(_speaker_label)

    _phase_badge = Label.new()
    _phase_badge.name = "PhaseBadge"
    _phase_badge.add_theme_color_override("font_color", Color(0.75, 0.80, 0.88))
    _phase_badge.add_theme_font_size_override("font_size", 14)
    header.add_child(_phase_badge)

    _body_text = RichTextLabel.new()
    _body_text.name = "BodyText"
    _body_text.bbcode_enabled = false
    _body_text.scroll_active = true
    _body_text.fit_content = false
    _body_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    _body_text.selection_enabled = true
    _body_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _body_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
    _body_text.size_flags_stretch_ratio = 0.65
    _body_text.custom_minimum_size = Vector2(0, 68)
    vbox.add_child(_body_text)

    _choices_scroll = ScrollContainer.new()
    _choices_scroll.name = "ChoicesScroll"
    _choices_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _choices_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
    _choices_scroll.custom_minimum_size = Vector2(0, 88)
    _choices_scroll.visible = false
    vbox.add_child(_choices_scroll)

    _choices_box = VBoxContainer.new()
    _choices_box.name = "ChoicesBox"
    _choices_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _choices_box.add_theme_constant_override("separation", 6)
    _choices_scroll.add_child(_choices_box)

    _effects_panel = PanelContainer.new()
    _effects_panel.name = "EffectsPanel"
    _effects_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _effects_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
    _effects_panel.size_flags_stretch_ratio = 1.35
    _effects_panel.custom_minimum_size = Vector2(0, 118)
    _effects_panel.visible = false
    var esb := StyleBoxFlat.new()
    esb.bg_color = Color(0.13, 0.15, 0.19, 0.95)
    esb.border_color = Color(0.38, 0.44, 0.54)
    esb.set_border_width_all(1)
    esb.set_corner_radius_all(4)
    esb.set_content_margin_all(8)
    _effects_panel.add_theme_stylebox_override("panel", esb)
    vbox.add_child(_effects_panel)

    var eff_v := VBoxContainer.new()
    eff_v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    eff_v.size_flags_vertical = Control.SIZE_EXPAND_FILL
    _effects_panel.add_child(eff_v)

    _effects_title = Label.new()
    _effects_title.text = "実適用結果（模擬アダプタ受領）"
    _effects_title.add_theme_color_override("font_color", Color(0.72, 0.90, 0.80))
    _effects_title.add_theme_font_size_override("font_size", 14)
    eff_v.add_child(_effects_title)

    var eff_scroll := ScrollContainer.new()
    eff_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    eff_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
    eff_scroll.custom_minimum_size = Vector2(0, 82)
    eff_v.add_child(eff_scroll)

    _effects_box = VBoxContainer.new()
    _effects_box.name = "EffectsBox"
    _effects_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _effects_box.add_theme_constant_override("separation", 2)
    eff_scroll.add_child(_effects_box)

    var footer := HBoxContainer.new()
    footer.alignment = BoxContainer.ALIGNMENT_END
    vbox.add_child(footer)

    _action_button = Button.new()
    _action_button.name = "ActionButton"
    _action_button.custom_minimum_size = Vector2(160, 34)
    _action_button.pressed.connect(_on_action_pressed)
    footer.add_child(_action_button)


static func _load_jp_font() -> Font:
    var path := "res://fonts/static/NotoSansJP-Regular.ttf"
    if FileAccess.file_exists(path):
        var ff := FontFile.new()
        if ff.load_dynamic_font(path) == OK:
            return ff
    if ResourceLoader.exists(path):
        var res := load(path)
        if res is Font:
            return res as Font
    return null
