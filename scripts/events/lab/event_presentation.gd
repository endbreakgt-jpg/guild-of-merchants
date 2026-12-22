extends Control
## EV-1b / EV-1c-1 / EV-1c-2 再利用可能な独立イベント表示部品 (EventPresentation)
##
## 責務:
## - 共通表示部品 `DialogStageView` を所有し、Lab固有の選択肢・実適用効果・操作ボタン・
##   入力ガードを接続する。
## - 抽選・条件評価・効果適用・Runner/Mock参照・ネタバレ診断表示を一切行わない。
## - 操作意図はシグナル（line_advance_requested / intro_confirm_requested / choice_selected / result_ack_requested）で通知する。
## - 連打・長押し・重複signal・描画直後同一フレーム入力・ESC/外側クリックによる進行を防止する。

const Formatter = preload("res://scripts/events/lab/event_effect_formatter.gd")
const StageViewScript = preload("res://scripts/events/ui/dialog_stage_view.gd")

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

var _stage_view: Control
var _phase_badge: Label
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


func get_stage_view() -> Control:
    _ensure_ui()
    return _stage_view


func clear_presentation() -> void:
    _ensure_ui()
    _current_view = {"phase": "idle"}
    _line_index = 0
    _action_submitted = false
    _choice_buttons.clear()
    _stage_view.call("clear_all")
    _clear_choices()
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
    _stage_view.call("set_warning_context", "%s|%s|%d" % [next_instance, next_phase, _line_index])

    if next_phase == "idle" or next_phase == "completed" or next_phase == "effect_pending":
        _stage_view.call("set_dimmer_visible", false, 0.45)
        _stage_view.call("set_window_visible", false)
        _stage_view.call("clear_legacy_portrait")
        _stage_view.call("clear_stage_visuals")
        _clear_choices()
        _clear_effects_box()
        _action_button.visible = false
        _action_button.disabled = true
        _action_button.text = ""
        visible = false
        return

    visible = true
    _stage_view.call("set_dimmer_visible", true, 0.45)
    _stage_view.call("set_window_visible", true)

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
    var p_rect: TextureRect = _stage_view.call("get_portrait_rect")
    var p_fb: Label = _stage_view.call("get_portrait_fallback")
    var sp_lbl: Label = _stage_view.call("get_speaker_label")
    var bd_txt: RichTextLabel = _stage_view.call("get_body_text")
    return {
        "visible": visible,
        "phase": String(_current_view.get("phase", "idle")),
        "line_index": _line_index,
        "speaker": sp_lbl.text,
        "body": bd_txt.text,
        "portrait_visible": p_rect.visible,
        "portrait_has_texture": p_rect.texture != null,
        "portrait_flip_h": p_rect.flip_h,
        "portrait_fallback_visible": p_fb.visible,
        "portrait_fallback_text": p_fb.text,
        "choices_visible": _choices_scroll.visible,
        "choices_texts": choices_texts,
        "effects_visible": _effects_panel.visible,
        "effects_texts": effect_texts,
        "action_visible": _action_button.visible,
        "action_text": _action_button.text,
        "action_disabled": _action_button.disabled,
        "stage": _stage_view.call("get_stage_snapshot"),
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


## 既存EV-1c-1テスト互換: ステージ立ち絵・フォールバック枠レイアウトを即時再計算する。
func _layout_stage_portraits() -> void:
    if _stage_view != null:
        _stage_view.call("layout_stage_portraits")


func _unhandled_input(event: InputEvent) -> void:
    if not visible:
        return
    if event.is_action_pressed("ui_cancel"):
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
        _stage_view.call("set_speaker_and_body", "", "")
        _stage_view.call("clear_legacy_portrait")
        _stage_view.call("clear_stage_visuals")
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
        _stage_view.call("set_speaker_and_body", "", "")
        _stage_view.call("clear_legacy_portrait")
        _stage_view.call("clear_stage_visuals")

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

    call_deferred("_clear_button_focus")


func _render_result_pending() -> void:
    _clear_choices()
    _choices_scroll.visible = false

    var status := String(_current_view.get("effect_status", ""))
    if status == "rejected":
        _phase_badge.text = "結果（適用失敗）"
        _stage_view.call("clear_legacy_portrait")
        _stage_view.call("clear_stage_visuals")
        var reason := String(_current_view.get("reason", ""))
        _stage_view.call("set_speaker_and_body", "", "効果を適用できませんでした（試験）\n理由: %s" % reason)
        _render_effects_box(["適用なし"])
        _action_button.visible = true
        _action_button.disabled = false
        _action_button.text = "閉じる / 確認"
        return

    var lines: Array = _current_view.get("result_lines", [])
    var applied_effects: Array = _current_view.get("applied_effects", [])
    if lines.is_empty():
        _phase_badge.text = "結果"
        _stage_view.call("set_speaker_and_body", "", "")
        _stage_view.call("clear_legacy_portrait")
        _stage_view.call("clear_stage_visuals")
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
    _stage_view.call("set_speaker_and_body", String(line.get("speaker", "")), String(line.get("text", "")))
    if line.has("stage") and typeof(line["stage"]) == TYPE_DICTIONARY:
        _stage_view.call("apply_stage", line["stage"] as Dictionary)
    else:
        _stage_view.call("apply_legacy_portrait", String(line.get("portrait", "")))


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
    if _stage_view != null:
        return

    set_anchors_preset(Control.PRESET_FULL_RECT)
    mouse_filter = Control.MOUSE_FILTER_STOP

    _stage_view = StageViewScript.new()
    _stage_view.name = "DialogStageView"
    _stage_view.call("set_window_layout", 0.46, 0.03, 0.97, 0.98)
    _stage_view.call("set_dimmer_mouse_filter", Control.MOUSE_FILTER_STOP)
    _stage_view.call("set_window_mouse_filter", Control.MOUSE_FILTER_STOP)
    _stage_view.connect("portrait_warning", func(p: String, r: String): portrait_warning.emit(p, r))
    _stage_view.connect("stage_image_warning", func(s: String, p: String, r: String): stage_image_warning.emit(s, p, r))
    add_child(_stage_view)

    # 本文欄の選択・ホイール操作を有効化（Lab用）
    var bd_txt: RichTextLabel = _stage_view.call("get_body_text")
    bd_txt.mouse_filter = Control.MOUSE_FILTER_STOP

    var header: HBoxContainer = _stage_view.call("get_header_row")
    _phase_badge = Label.new()
    _phase_badge.name = "PhaseBadge"
    _phase_badge.add_theme_color_override("font_color", Color(0.75, 0.80, 0.88))
    _phase_badge.add_theme_font_size_override("font_size", 14)
    header.add_child(_phase_badge)

    var vbox: VBoxContainer = _stage_view.call("get_content_vbox")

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
