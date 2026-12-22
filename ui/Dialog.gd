extends Panel
class_name Dialog

signal started
signal finished
signal advanced(index: int)

const StageViewScript = preload("res://scripts/events/ui/dialog_stage_view.gd")

@export var input_action_next: StringName = &"talk"
@export var chars_per_sec: float = 30.0
@export var debug_skip_delay: bool = false  # 全文即表示（デバッグ）
@export var dimmer_opacity: float = 0.55    # 暗幕の濃さ(0.0–1.0)
@export var portrait_node_path: NodePath    # ポートレート貼り付け先（未指定なら自動探索）

@onready var character_name: Label = $VBoxContainer/Name
@onready var content: RichTextLabel = $VBoxContainer/Content
@onready var next: Control = $Next
@onready var text_delay: Timer = $TextDelay  # 今回は未使用

var is_dialog_mode: bool = false
var text_to_display: Array[String] = []
var current_index: int = 0
var current_text_index: int = 0
var _input_block_until_ms: int = 0
var _char_accum: float = 0.0
var _current_line_text: String = ""

var _blocker: Control = null                # フルスクリーン入力ブロッカー
var _portrait_rect: TextureRect = null      # 互換用ポートレート参照
var _stage_view: Control = null             # EV-1c-2 共通ステージ表示部品
var _stage_next_badge: Label = null         # 送り可能インジケータ（共通窓ヘッダ内）
var _stage_suspended: bool = false          # MAP演出等の退避状態

# --- “ウィンドウだけ”一時非表示用 ---
var _window_hidden: bool = false
var _saved_panel_stylebox: StyleBox = null

func _ready() -> void:
    process_mode = Node.PROCESS_MODE_ALWAYS
    _setup_layout()
    _ensure_stage_view()
    _resolve_portrait_node()
    _hide_legacy_scene_widgets()
    if content:
        content.add_theme_color_override("default_color", Color(1, 1, 1))
        content.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        content.scroll_active = false
        content.text = ""
        content.visible_characters = 0
    visible = false
    if next:
        next.visible = false
    _set_next_indicator_visible(false)
    set_process(false)

# 画面下固定のレイアウト＆見た目（実描画は共通 DialogStageView へ委譲）
func _setup_layout() -> void:
    set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
    anchor_left = 0.0
    anchor_right = 1.0
    anchor_top = 1.0
    anchor_bottom = 1.0
    offset_left = 16
    offset_right = -16
    var h := 160
    offset_top = -h - 12
    offset_bottom = -12
    custom_minimum_size = Vector2(0, h)
    z_index = 999
    mouse_filter = Control.MOUSE_FILTER_IGNORE
    add_theme_stylebox_override("panel", StyleBoxEmpty.new())

func _ensure_stage_view() -> void:
    if _stage_view != null and is_instance_valid(_stage_view):
        return
    var sv: Control = StageViewScript.new()
    sv.name = "DialogStageView"
    sv.top_level = true
    sv.z_index = 1020
    sv.set_anchors_preset(Control.PRESET_FULL_RECT)
    sv.call("set_window_layout", 0.72, 0.03, 0.97, 0.98)
    sv.call("set_dimmer_visible", false, 0.0)
    sv.call("set_dimmer_mouse_filter", Control.MOUSE_FILTER_IGNORE)
    sv.call("set_window_mouse_filter", Control.MOUSE_FILTER_IGNORE)
    sv.visible = false
    add_child(sv)

    var header: HBoxContainer = sv.call("get_header_row")
    var nb := Label.new()
    nb.name = "NextBadge"
    nb.text = "次へ ▼"
    nb.add_theme_color_override("font_color", Color(0.95, 0.86, 0.56))
    nb.add_theme_font_size_override("font_size", 14)
    nb.mouse_filter = Control.MOUSE_FILTER_IGNORE
    nb.visible = false
    header.add_child(nb)
    _stage_next_badge = nb

    var body: RichTextLabel = sv.call("get_body_text")
    body.scroll_active = true
    body.selection_enabled = false
    body.mouse_filter = Control.MOUSE_FILTER_IGNORE

    _stage_view = sv

func _hide_legacy_scene_widgets() -> void:
    var vb := get_node_or_null("VBoxContainer") as CanvasItem
    if vb:
        vb.visible = false
    var pr := get_node_or_null("Portrait") as CanvasItem
    if pr:
        pr.visible = false
    var nx := get_node_or_null("Next") as CanvasItem
    if nx:
        nx.visible = false

func _set_next_indicator_visible(vis: bool) -> void:
    if _stage_next_badge != null and is_instance_valid(_stage_next_badge):
        _stage_next_badge.visible = vis
    # 既存互換用（元シーン側のNextノードは非表示のまま維持）
    if next:
        next.visible = false

# --- ポートレート表示先の解決 ---
func _resolve_portrait_node() -> void:
    _portrait_rect = null
    if _stage_view != null and is_instance_valid(_stage_view):
        _portrait_rect = _stage_view.call("get_portrait_rect") as TextureRect
        return
    if portrait_node_path != NodePath():
        var n := get_node_or_null(portrait_node_path)
        if n and n is TextureRect:
            _portrait_rect = n
    if _portrait_rect == null:
        var cand := find_child("Portrait", true, false)
        if cand and cand is TextureRect:
            _portrait_rect = cand
    if _portrait_rect == null:
        var cand2 := find_child("Character", true, false)
        if cand2 and cand2 is TextureRect:
            _portrait_rect = cand2
    if _portrait_rect == null:
        _portrait_rect = _find_first_texture_rect(self)
    if _portrait_rect:
        _portrait_rect.visible = _portrait_rect.texture != null

func _find_first_texture_rect(n: Node) -> TextureRect:
    if n is TextureRect:
        return n
    for ch in n.get_children():
        var r := _find_first_texture_rect(ch)
        if r:
            return r
    return null

# --- 入力ブロッカー（暗幕） ---
func _ensure_blocker() -> void:
    if _blocker and is_instance_valid(_blocker):
        return
    var b := Control.new()
    b.name = "InputBlocker"
    b.top_level = true
    b.mouse_filter = Control.MOUSE_FILTER_STOP
    b.focus_mode = Control.FOCUS_ALL
    b.set_anchors_preset(Control.PRESET_FULL_RECT)
    b.z_index = 998
    var dim := ColorRect.new()
    dim.name = "Dimmer"
    dim.color = Color(0, 0, 0, clamp(dimmer_opacity, 0.0, 1.0))
    dim.set_anchors_preset(Control.PRESET_FULL_RECT)
    dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
    b.add_child(dim)
    add_child(b)
    _blocker = b
    _blocker.visible = false

func _show_blocker() -> void:
    _ensure_blocker()
    if _blocker:
        _blocker.visible = true

func _hide_blocker() -> void:
    if _blocker and is_instance_valid(_blocker):
        _blocker.visible = false

# --- 公開API（共通ステージ / 旧ポートレート互換） ---
func get_stage_view() -> Control:
    _ensure_stage_view()
    return _stage_view

func get_stage_snapshot() -> Dictionary:
    _ensure_stage_view()
    return _stage_view.call("get_stage_snapshot")

func set_stage(stage: Dictionary) -> void:
    _ensure_stage_view()
    _stage_view.call("set_warning_context", "main_stage|%d" % current_index)
    if stage.is_empty():
        _stage_view.call("clear_stage_visuals")
        _stage_view.call("clear_legacy_portrait")
        return
    _stage_view.call("apply_stage", stage)

func clear_stage() -> void:
    _ensure_stage_view()
    _stage_view.call("clear_stage_visuals")
    _stage_view.call("clear_legacy_portrait")

func set_portrait(tex: Texture2D) -> void:
    _ensure_stage_view()
    _stage_view.call("clear_stage_visuals")
    var p_rect: TextureRect = _stage_view.call("get_portrait_rect")
    var p_fb: Label = _stage_view.call("get_portrait_fallback")
    var p_frame := _stage_view.find_child("PortraitFrame", true, false) as Control
    if p_rect:
        p_rect.texture = tex
        p_rect.flip_h = false
        p_rect.visible = tex != null
    if p_fb:
        p_fb.visible = false
        p_fb.text = ""
    if p_frame:
        p_frame.visible = tex != null

func set_portrait_by_path(path: String) -> void:
    _ensure_stage_view()
    var p := _normalize_portrait_path(path)
    _stage_view.call("set_warning_context", "main_legacy|%d" % current_index)
    _stage_view.call("apply_legacy_portrait", p)

func _normalize_portrait_path(p: String) -> String:
    var s := p.strip_edges()
    if s == "":
        return ""
    if s.begins_with("res://"):
        return s
    if s.find("/") == -1:
        s = "res://ui/portraits/%s" % s
    if s.get_extension() == "":
        s += ".png"
    return s

# --- ダイアログ制御 ---
func show_lines(lines: Array[String], speaker: String = "") -> void:
    _ensure_stage_view()
    # 単独通知や別ID開始時に前の会話の背景・立ち絵を残さない
    _stage_view.call("clear_stage_visuals")
    _stage_view.call("clear_legacy_portrait")
    text_to_display = []
    for s in lines:
        text_to_display.append(str(s))
    set_speaker(speaker)
    start_dialog()

func insert_lines(at_index: int, new_lines: Array[String]) -> void:
    if new_lines.is_empty():
        return
    if text_to_display == null:
        text_to_display = []

    at_index = clamp(at_index, 0, text_to_display.size())

    if is_dialog_mode and at_index <= current_index:
        current_index += new_lines.size()

    for i in range(new_lines.size() - 1, -1, -1):
        text_to_display.insert(at_index, String(new_lines[i]))

func append_lines(new_lines: Array[String]) -> void:
    insert_lines(text_to_display.size(), new_lines)

func set_speaker(speaker_name: String) -> void:
    if character_name:
        character_name.text = speaker_name
    _ensure_stage_view()
    _stage_view.call("set_speaker", speaker_name)

func start_dialog() -> void:
    _ensure_stage_view()
    _stage_suspended = false
    _set_message_window_hidden(false)
    if content:
        content.text = ""
        content.visible_characters = 0
    _stage_view.call("set_body", "", 0)
    current_text_index = 0
    current_index = 0
    _char_accum = 0.0
    _current_line_text = ""
    is_dialog_mode = true
    _ensure_on_top()
    _show_blocker()
    _stage_view.visible = true
    _stage_view.call("set_window_visible", true)
    visible = true
    _set_next_indicator_visible(false)
    _input_block_until_ms = Time.get_ticks_msec() + 200
    set_process(true)
    started.emit()

func stop_dialog() -> void:
    _ensure_stage_view()
    _stage_suspended = false
    _set_message_window_hidden(false)
    is_dialog_mode = false
    set_process(false)
    visible = false
    _set_next_indicator_visible(false)
    _current_line_text = ""
    _stage_view.call("clear_all")
    _stage_view.visible = false
    _hide_blocker()
    finished.emit()

func stop_dialog_keep_blocker() -> void:
    # プロローグの「間（beat）」演出: 暗幕とステージは維持し、会話ウィンドウだけ一時非表示
    _ensure_stage_view()
    is_dialog_mode = false
    set_process(false)
    visible = true
    _set_next_indicator_visible(false)
    _current_line_text = ""
    _show_blocker()
    _stage_view.visible = true
    _set_message_window_hidden(true)
    finished.emit()

## MAP演出等による一時退避（会話表示とブロッカーを隠し入力を解放）
func suspend_for_overlay() -> void:
    _ensure_stage_view()
    _stage_suspended = true
    is_dialog_mode = false
    set_process(false)
    _stage_view.visible = false
    _hide_blocker()

## 退避から同じ行で復帰
func resume_from_overlay() -> void:
    if not _stage_suspended:
        return
    _ensure_stage_view()
    _stage_suspended = false
    is_dialog_mode = true
    _show_blocker()
    _stage_view.visible = true
    _set_message_window_hidden(false)
    _stage_view.call("set_window_visible", true)
    _input_block_until_ms = Time.get_ticks_msec() + 200
    set_process(true)

func _process(delta: float) -> void:
    if not is_dialog_mode:
        return
    if debug_skip_delay:
        _show_line_instant()
        return
    if current_index >= text_to_display.size():
        stop_dialog()
        return
    var line := text_to_display[current_index]
    if line.length() == 0:
        _current_line_text = ""
        _apply_line_display("")
        _set_next_indicator_visible(true)
        return
    if _current_line_text != line:
        _current_line_text = line
        current_text_index = 0
        _char_accum = 0.0
        _apply_line_display(line, current_text_index)
    if current_text_index < line.length():
        _char_accum += delta * max(1.0, chars_per_sec)
        while _char_accum >= 1.0 and current_text_index < line.length():
            current_text_index += 1
            _char_accum -= 1.0
        if _char_accum < 0.0:
            _char_accum = 0.0
        _apply_line_display(line, current_text_index)
    else:
        _set_next_indicator_visible(true)

func _input(event: InputEvent) -> void:
    if not is_dialog_mode:
        return
    if Time.get_ticks_msec() < _input_block_until_ms:
        get_viewport().set_input_as_handled()
        return
    if event.is_action_pressed(input_action_next):
        if current_index >= text_to_display.size():
            stop_dialog()
        else:
            var line := text_to_display[current_index]
            if current_text_index < line.length() and current_text_index != 0:
                _current_line_text = line
                _apply_line_display(line)
                current_text_index = line.length()
                _set_next_indicator_visible(true)
            else:
                current_index += 1
                advanced.emit(current_index)
                if current_index < text_to_display.size():
                    current_text_index = 0
                    _set_next_indicator_visible(false)
                    _current_line_text = ""
                else:
                    stop_dialog()
        get_viewport().set_input_as_handled()
        return
    get_viewport().set_input_as_handled()

func _unhandled_input(_event: InputEvent) -> void:
    if is_dialog_mode:
        get_viewport().set_input_as_handled()
        return
    if _blocker and is_instance_valid(_blocker) and _blocker.visible:
        get_viewport().set_input_as_handled()

func _show_line_instant() -> void:
    if current_index >= text_to_display.size():
        stop_dialog()
        return
    var line := text_to_display[current_index]
    _current_line_text = line
    _apply_line_display(line)
    current_text_index = line.length()
    _set_next_indicator_visible(true)

func _ensure_on_top() -> void:
    if not top_level:
        top_level = true
    z_index = max(z_index, 999)
    if _blocker and is_instance_valid(_blocker):
        _blocker.z_index = 998
        _blocker.call_deferred("move_to_front")
    if _stage_view and is_instance_valid(_stage_view):
        _stage_view.z_index = 1020
        _stage_view.call_deferred("move_to_front")
    call_deferred("move_to_front")

func _apply_line_display(text: String, visible_chars: int = -1) -> void:
    if content:
        if content.text != text:
            content.text = text
        content.visible_characters = visible_chars
    if _stage_view != null and is_instance_valid(_stage_view):
        _stage_view.call("set_body", text, visible_chars)

func _set_message_window_hidden(hidden: bool) -> void:
    if hidden == _window_hidden:
        return
    if _stage_view != null and is_instance_valid(_stage_view):
        _stage_view.call("set_window_visible", not hidden)
    if hidden:
        _set_next_indicator_visible(false)
    _window_hidden = hidden
