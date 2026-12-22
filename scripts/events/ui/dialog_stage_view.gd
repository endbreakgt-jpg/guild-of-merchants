extends Control
## EV-1c-2 共通会話ステージ表示部品 (`scripts/events/ui/dialog_stage_view.gd`)
##
## 責務:
## - Event Lab (`EventPresentation`) と本編会話 (`ui/Dialog.gd`) で共有する受動的な表示層。
## - 背景（比率維持 cover・中央クロップ）、左右立ち絵（左原画 / 右自動水平反転・素材別反転禁止一覧、
##   比率維持・非拡大・下辺揃え、発言者強調 / 非発言側 RGB 0.60）、旧5列単独立ち絵、
##   欠損フォールバック（定寸同期 Panel）、共通外観の会話ウィンドウ（話者・本文）を描画する。
## - 入力・抽選・条件評価・効果適用・DEV命令・進行制御は一切持たない。

const DialogStage = preload("res://scripts/events/event_dialog_stage.gd")

const ACTIVE_MODULATE := Color(1.0, 1.0, 1.0, 1.0)
const INACTIVE_MODULATE := Color(0.60, 0.60, 0.60, 1.0)

## 右枠の水平反転禁止リスト（正規化済み res:// パス）。初期値は空。
## 将来、右向き専用差分や非対称装備の素材を追加する際にここへ登録するか set_right_flip_forbidden_paths() で設定する。
const DEFAULT_RIGHT_FLIP_FORBIDDEN_PATHS: Array[String] = []

signal portrait_warning(path: String, reason: String)
signal stage_image_warning(slot: String, path: String, reason: String)

var _built: bool = false
var _warning_context: String = ""
var _last_warned_portrait_key: String = ""
var _warned_stage_keys: Dictionary = {}
var _right_flip_forbidden: Dictionary = {}

# ステージ表示状態追跡（スナップショット・再描画レイアウト用）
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

var _window_top_anchor: float = 0.46
var _window_left_anchor: float = 0.03
var _window_right_anchor: float = 0.97
var _window_bottom_anchor: float = 0.98

var _dimmer: ColorRect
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

var _portrait_frame: PanelContainer
var _portrait_rect: TextureRect
var _portrait_fallback: Label

var _window_panel: PanelContainer
var _window_vbox: VBoxContainer
var _header_row: HBoxContainer
var _speaker_label: Label
var _body_text: RichTextLabel


func _init() -> void:
    set_right_flip_forbidden_paths(DEFAULT_RIGHT_FLIP_FORBIDDEN_PATHS)


func _ready() -> void:
    ensure_ui()


## 素材パスを反転禁止一覧との照合用に正規化する（空白除去・区切り統一・相対セグメント解決）。
static func normalize_asset_path(path: String) -> String:
    var s := path.strip_edges().replace("\\", "/")
    if s == "":
        return ""
    if s.begins_with("res://"):
        var tail := s.substr(6)
        var parts := tail.split("/", false)
        var stack: Array[String] = []
        for p_v in parts:
            var p := String(p_v)
            if p == "." or p == "":
                continue
            elif p == "..":
                if not stack.is_empty():
                    stack.pop_back()
            else:
                stack.append(p)
        return "res://" + "/".join(stack)
    return s.simplify_path()


func set_right_flip_forbidden_paths(paths: Array) -> void:
    _right_flip_forbidden.clear()
    for p_v in paths:
        var norm := normalize_asset_path(String(p_v))
        if norm != "":
            _right_flip_forbidden[norm] = true


func get_right_flip_forbidden_paths() -> Array[String]:
    var out: Array[String] = []
    for k in _right_flip_forbidden.keys():
        out.append(String(k))
    out.sort()
    return out


func is_right_flip_forbidden(path: String) -> bool:
    var norm := normalize_asset_path(path)
    if norm == "":
        return false
    return _right_flip_forbidden.has(norm)


func set_warning_context(ctx: String) -> void:
    _warning_context = ctx


func reset_warning_dedup() -> void:
    _last_warned_portrait_key = ""
    _warned_stage_keys.clear()


func set_dimmer_visible(is_vis: bool, opacity: float = 0.45) -> void:
    ensure_ui()
    _dimmer.color = Color(0.0, 0.0, 0.0, clamp(opacity, 0.0, 1.0))
    _dimmer.visible = is_vis


func set_dimmer_mouse_filter(mode: Control.MouseFilter) -> void:
    ensure_ui()
    _dimmer.mouse_filter = mode


func set_window_mouse_filter(mode: Control.MouseFilter) -> void:
    ensure_ui()
    _window_panel.mouse_filter = mode


func set_window_visible(is_vis: bool) -> void:
    ensure_ui()
    _window_panel.visible = is_vis


func set_window_layout(top_anchor: float, left_anchor: float = 0.03, right_anchor: float = 0.97, bottom_anchor: float = 0.98) -> void:
    _window_top_anchor = clamp(top_anchor, 0.25, 0.90)
    _window_left_anchor = left_anchor
    _window_right_anchor = right_anchor
    _window_bottom_anchor = bottom_anchor
    if _built:
        _apply_window_anchors()
        layout_stage_portraits()


func _apply_window_anchors() -> void:
    _window_panel.anchor_left = _window_left_anchor
    _window_panel.anchor_right = _window_right_anchor
    _window_panel.anchor_top = _window_top_anchor
    _window_panel.anchor_bottom = _window_bottom_anchor
    _stage_portraits_layer.anchor_bottom = _window_top_anchor
    # 旧5列単独立ち絵枠も会話窓より背面かつ下辺が会話窓上端に重ならないよう同期
    _portrait_frame.anchor_bottom = max(0.20, _window_top_anchor - 0.02)


func set_speaker_and_body(speaker: String, body: String) -> void:
    ensure_ui()
    _speaker_label.text = speaker
    _body_text.text = body
    _body_text.scroll_to_line(0)


func set_speaker(speaker: String) -> void:
    ensure_ui()
    _speaker_label.text = speaker


func set_body(body: String, visible_chars: int = -1) -> void:
    ensure_ui()
    if _body_text.text != body:
        _body_text.text = body
    _body_text.visible_characters = visible_chars


func get_header_row() -> HBoxContainer:
    ensure_ui()
    return _header_row


func get_content_vbox() -> VBoxContainer:
    ensure_ui()
    return _window_vbox


func get_window_panel() -> PanelContainer:
    ensure_ui()
    return _window_panel


func get_speaker_label() -> Label:
    ensure_ui()
    return _speaker_label


func get_body_text() -> RichTextLabel:
    ensure_ui()
    return _body_text


func get_portrait_rect() -> TextureRect:
    ensure_ui()
    return _portrait_rect


func get_portrait_fallback() -> Label:
    ensure_ui()
    return _portrait_fallback


func clear_all() -> void:
    ensure_ui()
    reset_warning_dedup()
    _dimmer.visible = false
    _window_panel.visible = false
    clear_legacy_portrait()
    clear_stage_visuals()


func clear_legacy_portrait() -> void:
    ensure_ui()
    _portrait_frame.visible = false
    _portrait_rect.texture = null
    _portrait_rect.flip_h = false
    _portrait_rect.visible = false
    _portrait_fallback.visible = false
    _portrait_fallback.text = ""


func clear_stage_visuals() -> void:
    ensure_ui()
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
    _stage_background.flip_h = false
    _stage_background.visible = false
    _stage_portraits_layer.visible = false
    _left_portrait.texture = null
    _left_portrait.flip_h = false
    _left_portrait.visible = false
    _left_portrait.modulate = ACTIVE_MODULATE
    _left_fallback_box.visible = false
    _left_fallback_lbl.text = ""
    _right_portrait.texture = null
    _right_portrait.flip_h = false
    _right_portrait.visible = false
    _right_portrait.modulate = ACTIVE_MODULATE
    _right_fallback_box.visible = false
    _right_fallback_lbl.text = ""


func apply_stage(stage: Dictionary) -> void:
    ensure_ui()
    clear_legacy_portrait()
    _stage_active = true
    var act := String(stage.get("active_side", "none"))
    if act != "left" and act != "right":
        act = "none"
    _stage_active_side = act

    var bg_path := String(stage.get("background", ""))
    var left_path := String(stage.get("left", ""))
    var right_path := String(stage.get("right", ""))

    # 1. 背景処理（常に flip_h = false）
    _stage_bg_path = bg_path
    _stage_bg_fallback = false
    _stage_background.flip_h = false
    if bg_path == "":
        _stage_bg_clip.visible = false
        _stage_background.texture = null
        _stage_background.visible = false
    else:
        var bg_res := load_safe_texture(bg_path, true)
        if bg_res.ok:
            _stage_bg_clip.visible = true
            _stage_background.texture = bg_res.texture
            _stage_background.flip_h = false
            _stage_background.visible = true
        else:
            _stage_bg_clip.visible = false
            _stage_background.texture = null
            _stage_background.flip_h = false
            _stage_background.visible = false
            _stage_bg_fallback = true
            _emit_stage_warning_once("background", bg_path, String(bg_res.reason))

    # 2. 左右立ち絵（透明空き枠、左原画・右水平反転［禁止リスト除く］、縦横比保持、下辺揃え）
    _stage_portraits_layer.visible = true
    var left_mod := ACTIVE_MODULATE if (act == "left" or act == "none") else INACTIVE_MODULATE
    var right_mod := ACTIVE_MODULATE if (act == "right" or act == "none") else INACTIVE_MODULATE

    _apply_stage_portrait_slot("left", left_path, left_mod)
    _apply_stage_portrait_slot("right", right_path, right_mod)
    call_deferred("layout_stage_portraits")


func _apply_stage_portrait_slot(slot: String, path: String, mod: Color) -> void:
    var rect: TextureRect = _left_portrait if slot == "left" else _right_portrait
    var fb_box: Panel = _left_fallback_box if slot == "left" else _right_fallback_box
    var fb_lbl: Label = _left_fallback_lbl if slot == "left" else _right_fallback_lbl
    var should_flip: bool = (slot == "right") and (path != "") and (not is_right_flip_forbidden(path))

    if slot == "left":
        _stage_left_path = path
    else:
        _stage_right_path = path

    # 前の表示値を残さないよう毎描画で明示設定
    rect.flip_h = false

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

    var res := load_safe_texture(path, true)
    if res.ok:
        rect.texture = res.texture
        rect.flip_h = should_flip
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
        rect.flip_h = false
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


func apply_legacy_portrait(path: String) -> void:
    ensure_ui()
    clear_stage_visuals()
    _portrait_rect.flip_h = false
    if path == "":
        clear_legacy_portrait()
        return

    _portrait_frame.visible = true
    if not _is_safe_legacy_res_path(path):
        _set_missing_legacy_portrait(path, "invalid_scheme")
        return

    var res := load_safe_texture(path, false)
    if res.ok:
        _portrait_rect.texture = res.texture
        _portrait_rect.flip_h = false
        _portrait_rect.visible = true
        _portrait_fallback.visible = false
        _portrait_fallback.text = ""
    else:
        _set_missing_legacy_portrait(path, String(res.reason))


func _set_missing_legacy_portrait(path: String, reason: String) -> void:
    _portrait_rect.texture = null
    _portrait_rect.flip_h = false
    _portrait_rect.visible = false
    _portrait_fallback.visible = true
    _portrait_fallback.text = "画像なし\n%s" % path.get_file()
    _emit_portrait_warning_once(path, reason)


func layout_stage_portraits() -> void:
    if not _built or not _stage_active:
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


func get_stage_snapshot() -> Dictionary:
    ensure_ui()
    return {
        "enabled": _stage_active,
        "active_side": _stage_active_side,
        "background": {
            "path": _stage_bg_path,
            "visible": _stage_background.visible,
            "has_texture": _stage_background.texture != null,
            "fallback": _stage_bg_fallback,
            "flip_h": _stage_background.flip_h,
        },
        "left": {
            "path": _stage_left_path,
            "visible": _left_portrait.visible,
            "has_texture": _left_portrait.texture != null,
            "fallback_visible": _stage_left_fallback_vis,
            "fallback_text": _stage_left_fallback_txt,
            "modulate": _left_portrait.modulate,
            "flip_h": _left_portrait.flip_h,
        },
        "right": {
            "path": _stage_right_path,
            "visible": _right_portrait.visible,
            "has_texture": _right_portrait.texture != null,
            "fallback_visible": _stage_right_fallback_vis,
            "fallback_text": _stage_right_fallback_txt,
            "modulate": _right_portrait.modulate,
            "flip_h": _right_portrait.flip_h,
        },
    }


func _emit_portrait_warning_once(path: String, reason: String) -> void:
    var key := "%s|%s" % [_warning_context, path]
    if _last_warned_portrait_key == key:
        return
    _last_warned_portrait_key = key
    portrait_warning.emit(path, reason)


func _emit_stage_warning_once(slot: String, path: String, reason: String) -> void:
    var key := "%s|%s|%s|%s" % [_warning_context, slot, path, reason]
    if _warned_stage_keys.has(key):
        return
    _warned_stage_keys[key] = true
    stage_image_warning.emit(slot, path, reason)


static func load_safe_texture(path: String, strict_stage_rule: bool) -> Dictionary:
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
            if is_raw_bitmap_ext and not exists_disk:
                var res_s: Resource = ResourceLoader.load(path, "Texture2D")
                if res_s is Texture2D:
                    tex = res_s as Texture2D
        else:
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


func ensure_ui() -> void:
    if _built:
        return
    _built = true

    set_anchors_preset(Control.PRESET_FULL_RECT)
    mouse_filter = Control.MOUSE_FILTER_IGNORE

    var font_reg: Font = load_jp_font()
    if font_reg != null:
        var th := Theme.new()
        th.default_font = font_reg
        th.default_font_size = 16
        theme = th

    # レイヤー1: 暗幕（既定は非表示・入力透過、呼出側で有効化/遮断を設定）
    _dimmer = ColorRect.new()
    _dimmer.name = "Dimmer"
    _dimmer.color = Color(0.0, 0.0, 0.0, 0.45)
    _dimmer.set_anchors_preset(Control.PRESET_FULL_RECT)
    _dimmer.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _dimmer.visible = false
    add_child(_dimmer)

    # レイヤー2: 専用背景画像（表示領域内、比率維持 cover / 中央クロップ、はみ出し防止）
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

    # レイヤー3: 拡張ステージ左右立ち絵（会話窓上域、下辺揃え、左右分割・非重複、空き枠完全透明）
    _stage_portraits_layer = Control.new()
    _stage_portraits_layer.name = "StagePortraitsLayer"
    _stage_portraits_layer.anchor_left = 0.02
    _stage_portraits_layer.anchor_top = 0.02
    _stage_portraits_layer.anchor_right = 0.98
    _stage_portraits_layer.anchor_bottom = _window_top_anchor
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
    _left_slot.resized.connect(layout_stage_portraits)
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
    _right_slot.resized.connect(layout_stage_portraits)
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

    # レイヤー4: 旧5列互換用単一立ち絵枠（中央上部〜左寄り、flip_h なし）
    _portrait_frame = PanelContainer.new()
    _portrait_frame.name = "PortraitFrame"
    _portrait_frame.anchor_left = 0.04
    _portrait_frame.anchor_top = 0.04
    _portrait_frame.anchor_right = 0.34
    _portrait_frame.anchor_bottom = max(0.20, _window_top_anchor - 0.02)
    _portrait_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
    var psb := StyleBoxFlat.new()
    psb.bg_color = Color(0.10, 0.11, 0.14, 0.90)
    psb.border_color = Color(0.45, 0.48, 0.55)
    psb.set_border_width_all(2)
    psb.set_corner_radius_all(6)
    _portrait_frame.add_theme_stylebox_override("panel", psb)
    _portrait_frame.visible = false
    add_child(_portrait_frame)

    _portrait_rect = TextureRect.new()
    _portrait_rect.name = "Portrait"
    _portrait_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
    _portrait_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
    _portrait_rect.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _portrait_rect.size_flags_vertical = Control.SIZE_EXPAND_FILL
    _portrait_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _portrait_rect.visible = false
    _portrait_frame.add_child(_portrait_rect)

    _portrait_fallback = Label.new()
    _portrait_fallback.name = "PortraitFallback"
    _portrait_fallback.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    _portrait_fallback.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    _portrait_fallback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    _portrait_fallback.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _portrait_fallback.size_flags_vertical = Control.SIZE_EXPAND_FILL
    _portrait_fallback.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _portrait_fallback.visible = false
    _portrait_frame.add_child(_portrait_fallback)

    # レイヤー5（最前面）: 共通会話ウィンドウ（話者・本文）
    _window_panel = PanelContainer.new()
    _window_panel.name = "EventWindow"
    _window_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
    var wsb := StyleBoxFlat.new()
    wsb.bg_color = Color(0.08, 0.09, 0.11, 0.94)
    wsb.border_color = Color(0.55, 0.50, 0.36)
    wsb.set_border_width_all(2)
    wsb.set_corner_radius_all(8)
    wsb.set_content_margin_all(12)
    _window_panel.add_theme_stylebox_override("panel", wsb)
    _window_panel.visible = false
    add_child(_window_panel)

    _window_vbox = VBoxContainer.new()
    _window_vbox.name = "Layout"
    _window_vbox.add_theme_constant_override("separation", 6)
    _window_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _window_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
    _window_panel.add_child(_window_vbox)

    _header_row = HBoxContainer.new()
    _header_row.name = "Header"
    _header_row.add_theme_constant_override("separation", 12)
    _window_vbox.add_child(_header_row)

    _speaker_label = Label.new()
    _speaker_label.name = "SpeakerLabel"
    _speaker_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _speaker_label.add_theme_color_override("font_color", Color(0.98, 0.88, 0.62))
    _speaker_label.add_theme_font_size_override("font_size", 18)
    _speaker_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _header_row.add_child(_speaker_label)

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
    _body_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _window_vbox.add_child(_body_text)

    _apply_window_anchors()


static func load_jp_font() -> Font:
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
