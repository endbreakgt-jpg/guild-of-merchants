extends Control
## EV-1b 再利用可能な独立イベント表示部品 (EventPresentation)
##
## 責務:
## - Runner.get_view().view と line_index のみを受け取り、話者・立ち絵・本文・選択肢・結果・実適用効果を描画する。
## - 抽選・条件評価・効果適用・Runner/Mock参照・ネタバレ診断表示を一切行わない。
## - 操作意図はシグナル（line_advance_requested / intro_confirm_requested / choice_selected / result_ack_requested）で通知する。
## - 連打・長押し・重複signal・描画直後同一フレーム入力・ESC/外側クリックによる進行を防止する。

const Formatter = preload("res://scripts/events/lab/event_effect_formatter.gd")

signal line_advance_requested(target_phase: String, next_line_index: int)
signal intro_confirm_requested
signal choice_selected(choice_id: String)
signal result_ack_requested
signal portrait_warning(path: String, reason: String)

var _current_view: Dictionary = {"phase": "idle"}
var _line_index: int = 0
var _action_submitted: bool = false
var _last_render_frame: int = -1
var _last_warned_portrait_key: String = ""

var _dimmer: ColorRect
var _portrait_frame: PanelContainer
var _portrait_rect: TextureRect
var _portrait_fallback: Label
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
    _choice_buttons.clear()
    _dimmer.visible = false
    _window_panel.visible = false
    _portrait_frame.visible = false
    _portrait_rect.texture = null
    _portrait_rect.visible = false
    _portrait_fallback.visible = false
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
        _portrait_frame.visible = false
        _portrait_rect.texture = null
        _portrait_rect.visible = false
        _portrait_fallback.visible = false
        _clear_choices()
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
    _effects_panel.visible = false

    if lines.is_empty():
        _phase_badge.text = "状況"
        _speaker_label.text = ""
        _body_text.text = ""
        _apply_portrait("")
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
    _effects_panel.visible = false
    _action_button.visible = false
    _action_button.disabled = true

    if not intro_lines.is_empty():
        var last_line: Dictionary = intro_lines[intro_lines.size() - 1]
        _apply_dialog_line(last_line)
    else:
        _speaker_label.text = ""
        _body_text.text = ""
        _apply_portrait("")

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
        btn.custom_minimum_size = Vector2(0, 38)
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
        _apply_portrait("")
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
        _apply_portrait("")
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
        _effects_panel.visible = false
        _action_button.text = "次へ (%d/%d)" % [idx + 1, lines.size()]
    else:
        _render_effects_box(Formatter.format_effects_list(applied_effects))
        _action_button.text = "閉じる / 確認"


func _apply_dialog_line(line: Dictionary) -> void:
    # 空話者は空文字列に上書きし、前行の名前を絶対に残さない
    _speaker_label.text = String(line.get("speaker", ""))
    _body_text.text = String(line.get("text", ""))
    _body_text.scroll_to_line(0)
    _apply_portrait(String(line.get("portrait", "")))


func _apply_portrait(path: String) -> void:
    if path == "":
        _portrait_frame.visible = false
        _portrait_rect.texture = null
        _portrait_rect.visible = false
        _portrait_fallback.visible = false
        _portrait_fallback.text = ""
        return

    _portrait_frame.visible = true
    if not path.begins_with("res://"):
        _set_missing_portrait(path, "invalid_scheme")
        return

    var tex: Texture2D = null
    if FileAccess.file_exists(path):
        var img := Image.load_from_file(ProjectSettings.globalize_path(path))
        if img != null and not img.is_empty():
            tex = ImageTexture.create_from_image(img)
    if tex == null and ResourceLoader.exists(path):
        var res: Resource = load(path)
        if res is Texture2D:
            tex = res as Texture2D

    if tex != null:
        _portrait_rect.texture = tex
        _portrait_rect.visible = true
        _portrait_fallback.visible = false
        _portrait_fallback.text = ""
    else:
        var reason := "not_texture2d" if (FileAccess.file_exists(path) or ResourceLoader.exists(path)) else "resource_not_found"
        _set_missing_portrait(path, reason)


func _set_missing_portrait(path: String, reason: String) -> void:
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


func _render_effects_box(items: Array[String]) -> void:
    for c in _effects_box.get_children():
        c.queue_free()
        _effects_box.remove_child(c)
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

    # 暗幕（外側クリックによる無償キャンセルを防止）
    _dimmer = ColorRect.new()
    _dimmer.name = "Dimmer"
    _dimmer.color = Color(0.0, 0.0, 0.0, 0.45)
    _dimmer.set_anchors_preset(Control.PRESET_FULL_RECT)
    _dimmer.mouse_filter = Control.MOUSE_FILTER_STOP
    add_child(_dimmer)

    # 立ち絵枠（中央上部〜左寄り）
    _portrait_frame = PanelContainer.new()
    _portrait_frame.name = "PortraitFrame"
    _portrait_frame.anchor_left = 0.04
    _portrait_frame.anchor_top = 0.04
    _portrait_frame.anchor_right = 0.34
    _portrait_frame.anchor_bottom = 0.48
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

    # メイン会話／選択／結果ウィンドウ（下部固定・十分な高さとスクロール確保）
    _window_panel = PanelContainer.new()
    _window_panel.name = "EventWindow"
    _window_panel.anchor_left = 0.03
    _window_panel.anchor_right = 0.97
    _window_panel.anchor_top = 0.50
    _window_panel.anchor_bottom = 0.97
    _window_panel.mouse_filter = Control.MOUSE_FILTER_STOP
    var wsb := StyleBoxFlat.new()
    wsb.bg_color = Color(0.08, 0.09, 0.11, 0.94)
    wsb.border_color = Color(0.55, 0.50, 0.36)
    wsb.set_border_width_all(2)
    wsb.set_corner_radius_all(8)
    wsb.set_content_margin_all(14)
    _window_panel.add_theme_stylebox_override("panel", wsb)
    add_child(_window_panel)

    var vbox := VBoxContainer.new()
    vbox.name = "Layout"
    vbox.add_theme_constant_override("separation", 8)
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
    _body_text.custom_minimum_size = Vector2(0, 84)
    vbox.add_child(_body_text)

    _choices_scroll = ScrollContainer.new()
    _choices_scroll.name = "ChoicesScroll"
    _choices_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _choices_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
    _choices_scroll.custom_minimum_size = Vector2(0, 96)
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
    _effects_panel.custom_minimum_size = Vector2(0, 140)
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
    eff_scroll.custom_minimum_size = Vector2(0, 110)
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
    _action_button.custom_minimum_size = Vector2(160, 36)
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
