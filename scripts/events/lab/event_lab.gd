extends Control
## EV-1b Event Lab メイン画面
##
## 構成:
## - 上部: 「Event Lab / 試験専用・模擬効果」明示バナー、状態・trigger_id・適用件数表示
## - 左列: カタログ指定、seed・新規セッション開始、プリセット、基本/詳細Context入力、通常抽選/強制発生、模擬拒否設定
## - 中央: EventPresentation（独立イベント表示部品）および待機/NONE表示
## - 右列: 試験用チェックポイント保存/復元、操作ログ（コピー可・最大200件）、診断（ネタバレあり・初期非表示）

const ControllerScript = preload("res://scripts/events/lab/event_lab_controller.gd")
const PresentationScene = preload("res://scenes/event_lab/event_presentation.tscn")

var _controller
var _presentation: Control

# Top bar
var _status_label: Label
var _error_banner: Label
var _halt_discard_btn: Button
var _halt_dialog: ConfirmationDialog

# Left panel controls
var _catalog_preset_opt: OptionButton
var _catalog_path_edit: LineEdit
var _travel_seed_edit: LineEdit
var _personal_seed_edit: LineEdit
var _init_session_btn: Button
var _preset_buttons: Array[Button] = []
var _category_opt: OptionButton
var _none_weight_edit: LineEdit
var _day_edit: LineEdit
var _day_plus_btn: Button
var _scope_edit: LineEdit
var _draw_btn: Button
var _force_opt: OptionButton
var _force_btn: Button
var _mock_reject_chk: CheckBox
var _mock_reason_edit: LineEdit
var _details_toggle_btn: CheckButton
var _details_box: VBoxContainer
var _optional_controls: Dictionary = {} # key -> {"chk": CheckBox, "edit": LineEdit}

# Center panel
var _center_idle_box: VBoxContainer
var _center_idle_label: Label
var _presentation_host: Control

# Right panel
var _cp_status_label: Label
var _cp_save_btn: Button
var _cp_restore_btn: Button
var _log_view: TextEdit
var _diag_toggle_btn: CheckButton
var _diag_view: TextEdit

var _syncing_ui: bool = false


func _ready() -> void:
    _controller = ControllerScript.new()
    _build_ui()
    _connect_signals()
    _apply_form_to_widgets(_controller.get_form_state())
    _controller.initialize_session(
        ControllerScript.DEFAULT_CATALOG_PATH,
        "12345",
        "67890"
    )
    _refresh_all()


func get_controller():
    return _controller


func get_presentation() -> Control:
    return _presentation


func _connect_signals() -> void:
    _controller.state_changed.connect(_refresh_all)
    _controller.error_reported.connect(_on_error_reported)

    _presentation.line_advance_requested.connect(_on_pres_line_advance)
    _presentation.intro_confirm_requested.connect(_on_pres_intro_confirm)
    _presentation.choice_selected.connect(_on_pres_choice_selected)
    _presentation.result_ack_requested.connect(_on_pres_result_ack)
    _presentation.portrait_warning.connect(_on_pres_portrait_warning)
    _presentation.stage_image_warning.connect(_on_pres_stage_image_warning)


func _on_error_reported(code: String, message: String) -> void:
    if code == "":
        _error_banner.text = "エラー通知: なし"
        _error_banner.add_theme_color_override("font_color", Color(0.65, 0.72, 0.80))
    else:
        _error_banner.text = "エラー [%s]: %s" % [code, message]
        _error_banner.add_theme_color_override("font_color", Color(1.0, 0.50, 0.48))


func _on_pres_line_advance(_target_phase: String, _next_idx: int) -> void:
    var ph: String = _controller.get_phase()
    if ph == "intro_pending":
        _controller.advance_or_confirm_intro()
    elif ph == "result_pending":
        _controller.advance_or_ack_result()


func _on_pres_intro_confirm() -> void:
    _controller.advance_or_confirm_intro()


func _on_pres_choice_selected(choice_id: String) -> void:
    _controller.select_choice(choice_id)


func _on_pres_result_ack() -> void:
    _controller.advance_or_ack_result()


func _on_pres_portrait_warning(path: String, reason: String) -> void:
    _controller.record_presentation_warning(path, reason)
    _refresh_logs_only()


func _on_pres_stage_image_warning(slot: String, path: String, reason: String) -> void:
    _controller.record_stage_image_warning(slot, path, reason)
    _refresh_logs_only()


func _collect_form_from_widgets() -> Dictionary:
    var cat := "travel" if _category_opt.selected == 0 else "personal"
    var form := {
        "category": cat,
        "none_weight": _none_weight_edit.text,
        "day": _day_edit.text,
        "scope_id": _scope_edit.text,
    }
    for k in _optional_controls.keys():
        var item: Dictionary = _optional_controls[k]
        form[k] = {
            "enabled": (item["chk"] as CheckBox).button_pressed,
            "value": (item["edit"] as LineEdit).text,
        }
    return form


func _apply_form_to_widgets(form: Dictionary) -> void:
    _syncing_ui = true
    var cat := String(form.get("category", "travel"))
    _category_opt.selected = 0 if cat == "travel" else 1
    _none_weight_edit.text = String(form.get("none_weight", "0"))
    _day_edit.text = String(form.get("day", "10"))
    _scope_edit.text = String(form.get("scope_id", "route_01_02"))
    for k in _optional_controls.keys():
        var item: Dictionary = _optional_controls[k]
        var ent: Dictionary = form.get(k, {"enabled": true, "value": ""})
        (item["chk"] as CheckBox).button_pressed = bool(ent.get("enabled", true))
        (item["edit"] as LineEdit).text = String(ent.get("value", ""))
        (item["edit"] as LineEdit).editable = bool(ent.get("enabled", true))
    _syncing_ui = false


func _sync_form_to_controller() -> Dictionary:
    if _syncing_ui:
        return {"ok": true, "code": "", "message": ""}
    if _controller.is_active_phase() or _controller.is_halted():
        return {"ok": false, "code": "input_locked", "message": "進行中は設定を変更できません"}
    var fs_res: Dictionary = _controller.set_form_state(_collect_form_from_widgets())
    if not fs_res.ok:
        _on_error_reported(String(fs_res.get("code", "")), String(fs_res.get("message", "")))
        return fs_res
    var mr_res: Dictionary = _controller.set_mock_reject_mode(_mock_reject_chk.button_pressed, _mock_reason_edit.text)
    if not mr_res.ok:
        _on_error_reported(String(mr_res.get("code", "")), String(mr_res.get("message", "")))
        return mr_res
    _on_error_reported("", "")
    return {"ok": true, "code": "", "message": ""}


func _refresh_all() -> void:
    var st: Dictionary = _controller.get_status_summary()
    var ph := String(st.get("phase", "uninitialized"))
    var active: bool = _controller.is_active_phase()
    var halted: bool = _controller.is_halted()
    var can_begin: bool = _controller.can_begin_event()

    _status_label.text = "フェーズ: %s | 次トリガー: %s | 模擬適用件数: %d | 状態: %s" % [
        ph,
        String(st.get("next_trigger_id", "-")),
        int(st.get("applied_count", 0)),
        String(st.get("status_note", "")),
    ]

    var err_d: Dictionary = st.get("last_error", {"code": "", "message": ""})
    if String(err_d.get("code", "")) == "":
        _error_banner.text = "エラー通知: なし"
        _error_banner.add_theme_color_override("font_color", Color(0.65, 0.72, 0.80))
    else:
        _error_banner.text = "エラー [%s]: %s" % [err_d["code"], err_d["message"]]
        _error_banner.add_theme_color_override("font_color", Color(1.0, 0.50, 0.48))

    _halt_discard_btn.visible = halted

    # 左パネル入力ロック制御（進行中・停止中は設定編集/リセット/開始不可）
    var inputs_editable := (not active) and (not halted)
    _catalog_preset_opt.disabled = not inputs_editable
    _catalog_path_edit.editable = inputs_editable
    _travel_seed_edit.editable = inputs_editable
    _personal_seed_edit.editable = inputs_editable
    _init_session_btn.disabled = active # halted時は再初期化可(エラー時のみ明示破棄ボタン推奨だがinitはactive中のみ禁止)
    if halted:
        _init_session_btn.disabled = true

    for pb in _preset_buttons:
        pb.disabled = not inputs_editable
    _category_opt.disabled = not inputs_editable
    _none_weight_edit.editable = inputs_editable
    _day_edit.editable = inputs_editable
    _day_plus_btn.disabled = not inputs_editable
    _scope_edit.editable = inputs_editable
    _mock_reject_chk.disabled = not inputs_editable
    _mock_reason_edit.editable = inputs_editable
    for k in _optional_controls.keys():
        var item: Dictionary = _optional_controls[k]
        var chk := item["chk"] as CheckBox
        var ed := item["edit"] as LineEdit
        chk.disabled = not inputs_editable
        ed.editable = inputs_editable and chk.button_pressed

    _draw_btn.disabled = not can_begin
    _force_opt.disabled = not can_begin
    _force_btn.disabled = not can_begin or _force_opt.item_count == 0

    # カタログイベント一覧更新（変更時のみ）
    _refresh_force_options()

    # 中央表示更新
    var view: Dictionary = _controller.get_current_view()
    _presentation.present_view(view, _controller.get_cursor_line())
    if ph == "intro_pending" or ph == "choice_pending" or ph == "result_pending":
        _center_idle_box.visible = false
    else:
        _center_idle_box.visible = true
        if not st.get("catalog_loaded", false):
            _center_idle_label.text = "カタログ読込エラー。左パネルからパスを確認し「新規セッション開始」を押してください。"
        elif ph == "completed" and String(view.get("outcome", "")) == "none":
            _center_idle_label.text = "完了：イベントなし（NONE / プレイヤー会話なし）\n次トリガー: %s" % String(st.get("next_trigger_id", ""))
        elif ph == "completed":
            _center_idle_label.text = "完了（イベント終了）\n左パネルから次の抽選または強制発生を実行できます。"
        else:
            _center_idle_label.text = "待機中 (idle)\n左パネルで条件を設定し「通常抽選」または「強制発生」を実行してください。"

    # 右パネルチェックポイント
    var has_cp := bool(st.get("has_checkpoint", false))
    _cp_status_label.text = "チェックポイント: %s" % ("保存あり（メモリ保持）" if has_cp else "なし")
    _cp_save_btn.disabled = (not _controller.is_catalog_loaded()) or halted or (ph == "effect_pending")
    _cp_restore_btn.disabled = (not has_cp) or (not _controller.is_catalog_loaded())

    _refresh_logs_only()
    _refresh_diagnostics()


func _refresh_force_options() -> void:
    var eids: Array[String] = _controller.get_event_ids()
    var prev_text := ""
    if _force_opt.selected >= 0 and _force_opt.selected < _force_opt.item_count:
        prev_text = _force_opt.get_item_text(_force_opt.selected)
    var need_rebuild := (_force_opt.item_count != eids.size())
    if not need_rebuild:
        for i in eids.size():
            var s: Dictionary = _controller.get_event_summary(eids[i])
            var label := "%s [%s w=%d]" % [eids[i], String(s.get("category", "")), int(s.get("weight", 0))]
            if _force_opt.get_item_text(i) != label:
                need_rebuild = true
                break
    if not need_rebuild:
        return
    _force_opt.clear()
    var restore_idx := 0
    for i in eids.size():
        var s: Dictionary = _controller.get_event_summary(eids[i])
        var label := "%s [%s w=%d]" % [eids[i], String(s.get("category", "")), int(s.get("weight", 0))]
        _force_opt.add_item(label)
        _force_opt.set_item_metadata(i, eids[i])
        if label == prev_text:
            restore_idx = i
    if _force_opt.item_count > 0:
        _force_opt.selected = restore_idx


func _refresh_logs_only() -> void:
    var logs: Array[String] = _controller.get_logs()
    _log_view.text = "\n".join(logs)
    if _log_view.get_line_count() > 0:
        _log_view.set_caret_line(_log_view.get_line_count() - 1)


func _refresh_diagnostics() -> void:
    var open := _diag_toggle_btn.button_pressed
    _diag_view.visible = open
    if not open:
        _diag_view.text = ""
        return
    var diag: Dictionary = _controller.get_spoiler_diagnostics()
    _diag_view.text = JSON.stringify(diag, "  ")


func _on_catalog_preset_selected(idx: int) -> void:
    if idx == 0:
        _catalog_path_edit.text = ControllerScript.DEFAULT_CATALOG_PATH
    elif idx == 1:
        _catalog_path_edit.text = ControllerScript.SHOWCASE_CATALOG_PATH
    elif idx == 2:
        _catalog_path_edit.text = ControllerScript.STAGE_CATALOG_PATH


func _on_init_session_pressed() -> void:
    _sync_form_to_controller()
    _controller.initialize_session(_catalog_path_edit.text, _travel_seed_edit.text, _personal_seed_edit.text)


func _on_halt_discard_pressed() -> void:
    _halt_dialog.popup_centered()


func _on_halt_discard_confirmed() -> void:
    _controller.discard_halted_session(true)


func _on_preset_pressed(preset_name: String) -> void:
    var sync_r := _sync_form_to_controller()
    if not sync_r.ok:
        return
    var res: Dictionary = _controller.apply_preset(preset_name)
    if res.ok:
        _apply_form_to_widgets(_controller.get_form_state())


func _on_day_plus_pressed() -> void:
    var sync_r := _sync_form_to_controller()
    if not sync_r.ok:
        return
    var res: Dictionary = _controller.increment_day(1)
    if res.ok:
        _apply_form_to_widgets(_controller.get_form_state())


func _on_draw_pressed() -> void:
    var sync_r := _sync_form_to_controller()
    if not sync_r.ok:
        return
    _controller.trigger_draw()


func _on_force_pressed() -> void:
    if _force_opt.selected < 0 or _force_opt.selected >= _force_opt.item_count:
        return
    var sync_r := _sync_form_to_controller()
    if not sync_r.ok:
        return
    var fid := String(_force_opt.get_item_metadata(_force_opt.selected))
    _controller.trigger_forced(fid)


func _on_save_checkpoint_pressed() -> void:
    if not _controller.is_active_phase() and not _controller.is_halted():
        var sync_r := _sync_form_to_controller()
        if not sync_r.ok:
            return
    _controller.save_checkpoint()


func _on_restore_checkpoint_pressed() -> void:
    var res: Dictionary = _controller.restore_checkpoint()
    if res.ok:
        _apply_form_to_widgets(_controller.get_form_state())
        var meta_cfg: Dictionary = _controller.get_mock_reject_config()
        var st: Dictionary = _controller.get_status_summary()
        _syncing_ui = true
        var rest_cat := String(st.get("catalog_path", ControllerScript.DEFAULT_CATALOG_PATH))
        _catalog_path_edit.text = rest_cat
        if rest_cat == ControllerScript.DEFAULT_CATALOG_PATH:
            _catalog_preset_opt.selected = 0
        elif rest_cat == ControllerScript.SHOWCASE_CATALOG_PATH:
            _catalog_preset_opt.selected = 1
        elif rest_cat == ControllerScript.STAGE_CATALOG_PATH:
            _catalog_preset_opt.selected = 2
        _travel_seed_edit.text = String(st.get("travel_seed", "12345"))
        _personal_seed_edit.text = String(st.get("personal_seed", "67890"))
        _mock_reject_chk.button_pressed = bool(meta_cfg.get("enabled", false))
        _mock_reason_edit.text = String(meta_cfg.get("reason", "mock_rejected"))
        _syncing_ui = false
        _refresh_all()


func _build_ui() -> void:
    set_anchors_preset(Control.PRESET_FULL_RECT)
    var font_reg: Font = _load_jp_font()
    var th := Theme.new()
    if font_reg != null:
        th.default_font = font_reg
        th.default_font_size = 14
    var btn_norm := StyleBoxFlat.new()
    btn_norm.bg_color = Color(0.22, 0.27, 0.35, 1.0)
    btn_norm.border_color = Color(0.45, 0.55, 0.70, 1.0)
    btn_norm.set_border_width_all(1)
    btn_norm.set_corner_radius_all(4)
    btn_norm.set_content_margin_all(6)
    var btn_hov := btn_norm.duplicate()
    btn_hov.bg_color = Color(0.28, 0.35, 0.45, 1.0)
    var btn_dis := btn_norm.duplicate()
    btn_dis.bg_color = Color(0.15, 0.16, 0.19, 1.0)
    btn_dis.border_color = Color(0.26, 0.28, 0.32, 1.0)
    th.set_stylebox("normal", "Button", btn_norm)
    th.set_stylebox("hover", "Button", btn_hov)
    th.set_stylebox("pressed", "Button", btn_hov)
    th.set_stylebox("disabled", "Button", btn_dis)
    theme = th

    var bg := ColorRect.new()
    bg.color = Color(0.11, 0.12, 0.15, 1.0)
    bg.set_anchors_preset(Control.PRESET_FULL_RECT)
    add_child(bg)

    var root_margin := MarginContainer.new()
    root_margin.set_anchors_preset(Control.PRESET_FULL_RECT)
    root_margin.add_theme_constant_override("margin_left", 10)
    root_margin.add_theme_constant_override("margin_right", 10)
    root_margin.add_theme_constant_override("margin_top", 8)
    root_margin.add_theme_constant_override("margin_bottom", 8)
    add_child(root_margin)

    var root_vbox := VBoxContainer.new()
    root_vbox.add_theme_constant_override("separation", 8)
    root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
    root_margin.add_child(root_vbox)

    # Top banner
    var top_panel := PanelContainer.new()
    var tsb := StyleBoxFlat.new()
    tsb.bg_color = Color(0.16, 0.19, 0.24, 1.0)
    tsb.border_color = Color(0.45, 0.52, 0.65)
    tsb.set_border_width_all(1)
    tsb.set_corner_radius_all(4)
    tsb.set_content_margin_all(8)
    top_panel.add_theme_stylebox_override("panel", tsb)
    root_vbox.add_child(top_panel)

    var top_v := VBoxContainer.new()
    top_v.add_theme_constant_override("separation", 4)
    top_panel.add_child(top_v)

    var title_row := HBoxContainer.new()
    title_row.add_theme_constant_override("separation", 12)
    top_v.add_child(title_row)

    var banner_lbl := Label.new()
    banner_lbl.name = "BannerLabel"
    banner_lbl.text = "Event Lab / 試験専用・模擬効果（実経済・日付・本編セーブとは独立）"
    banner_lbl.add_theme_color_override("font_color", Color(1.0, 0.86, 0.48))
    banner_lbl.add_theme_font_size_override("font_size", 17)
    banner_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    title_row.add_child(banner_lbl)

    _halt_discard_btn = Button.new()
    _halt_discard_btn.name = "HaltDiscardButton"
    _halt_discard_btn.text = "停止セッション破棄"
    _halt_discard_btn.visible = false
    _halt_discard_btn.pressed.connect(_on_halt_discard_pressed)
    title_row.add_child(_halt_discard_btn)

    _status_label = Label.new()
    _status_label.name = "StatusLabel"
    _status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    top_v.add_child(_status_label)

    _error_banner = Label.new()
    _error_banner.name = "ErrorBanner"
    _error_banner.text = "エラー通知: なし"
    _error_banner.add_theme_color_override("font_color", Color(0.65, 0.72, 0.80))
    _error_banner.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    _error_banner.visible = true
    top_v.add_child(_error_banner)

    # 3-Column body
    var cols := HBoxContainer.new()
    cols.name = "MainColumns"
    cols.add_theme_constant_override("separation", 10)
    cols.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    cols.size_flags_vertical = Control.SIZE_EXPAND_FILL
    root_vbox.add_child(cols)

    # --- LEFT PANEL (Settings & Execution) ---
    var left_panel := PanelContainer.new()
    left_panel.name = "LeftPanel"
    left_panel.custom_minimum_size = Vector2(360, 0)
    left_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
    var lsb := StyleBoxFlat.new()
    lsb.bg_color = Color(0.14, 0.16, 0.20, 1.0)
    lsb.border_color = Color(0.32, 0.36, 0.44)
    lsb.set_border_width_all(1)
    lsb.set_corner_radius_all(4)
    lsb.set_content_margin_all(8)
    left_panel.add_theme_stylebox_override("panel", lsb)
    cols.add_child(left_panel)

    var left_scroll := ScrollContainer.new()
    left_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
    left_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    left_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
    left_panel.add_child(left_scroll)

    var left_v := VBoxContainer.new()
    left_v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    left_v.add_theme_constant_override("separation", 6)
    left_scroll.add_child(left_v)

    _add_section_header(left_v, "1. カタログ / セッション初期化")
    _catalog_preset_opt = OptionButton.new()
    _catalog_preset_opt.name = "CatalogPresetOption"
    _catalog_preset_opt.clip_text = true
    _catalog_preset_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _catalog_preset_opt.add_item("既定: ev1a_events.json (4件)")
    _catalog_preset_opt.add_item("EV-1b表示: ev1b_presentation_fixture.json")
    _catalog_preset_opt.add_item("EV-1c-1ステージ: ev1c1_stage_fixture.json")
    _catalog_preset_opt.item_selected.connect(_on_catalog_preset_selected)
    left_v.add_child(_catalog_preset_opt)

    _catalog_path_edit = LineEdit.new()
    _catalog_path_edit.name = "CatalogPathEdit"
    _catalog_path_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _catalog_path_edit.text = ControllerScript.DEFAULT_CATALOG_PATH
    left_v.add_child(_catalog_path_edit)

    var seed_grid := GridContainer.new()
    seed_grid.columns = 2
    seed_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    seed_grid.add_theme_constant_override("h_separation", 6)
    seed_grid.add_theme_constant_override("v_separation", 4)
    left_v.add_child(seed_grid)

    var ts_lbl := Label.new(); ts_lbl.text = "travel_seed"
    _travel_seed_edit = LineEdit.new(); _travel_seed_edit.name = "TravelSeedEdit"; _travel_seed_edit.text = "12345"; _travel_seed_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    var ps_lbl := Label.new(); ps_lbl.text = "personal_seed"
    _personal_seed_edit = LineEdit.new(); _personal_seed_edit.name = "PersonalSeedEdit"; _personal_seed_edit.text = "67890"; _personal_seed_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    seed_grid.add_child(ts_lbl); seed_grid.add_child(_travel_seed_edit)
    seed_grid.add_child(ps_lbl); seed_grid.add_child(_personal_seed_edit)

    _init_session_btn = Button.new()
    _init_session_btn.name = "InitSessionButton"
    _init_session_btn.text = "新規セッション開始（履歴/採番/保存初期化）"
    _init_session_btn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    _init_session_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _init_session_btn.pressed.connect(_on_init_session_pressed)
    left_v.add_child(_init_session_btn)

    _add_section_header(left_v, "2. プリセット・基本条件")
    var preset_row := GridContainer.new()
    preset_row.columns = 2
    preset_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    preset_row.add_theme_constant_override("h_separation", 6)
    preset_row.add_theme_constant_override("v_separation", 4)
    left_v.add_child(preset_row)
    for pair in [["護衛あり", "escort_on"], ["護衛なし", "escort_off"], ["祭りあり", "festival_on"], ["祭りなし", "festival_off"]]:
        var pb := Button.new()
        pb.text = pair[0]
        pb.name = "Preset_%s" % pair[1]
        pb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        pb.pressed.connect(_on_preset_pressed.bind(pair[1]))
        preset_row.add_child(pb)
        _preset_buttons.append(pb)

    var basic_grid := GridContainer.new()
    basic_grid.columns = 2
    basic_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    basic_grid.add_theme_constant_override("h_separation", 6)
    basic_grid.add_theme_constant_override("v_separation", 4)
    left_v.add_child(basic_grid)

    var cat_l := Label.new(); cat_l.text = "category"
    _category_opt = OptionButton.new(); _category_opt.name = "CategoryOption"
    _category_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _category_opt.add_item("travel"); _category_opt.add_item("personal")
    _category_opt.item_selected.connect(func(_i): _sync_form_to_controller())
    basic_grid.add_child(cat_l); basic_grid.add_child(_category_opt)

    var nw_l := Label.new(); nw_l.text = "none_weight"
    _none_weight_edit = LineEdit.new(); _none_weight_edit.name = "NoneWeightEdit"; _none_weight_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _none_weight_edit.text_changed.connect(func(_t): _sync_form_to_controller())
    basic_grid.add_child(nw_l); basic_grid.add_child(_none_weight_edit)

    var day_l := Label.new(); day_l.text = "day"
    var day_row := HBoxContainer.new(); day_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL; day_row.add_theme_constant_override("separation", 4)
    _day_edit = LineEdit.new(); _day_edit.name = "DayEdit"; _day_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _day_edit.text_changed.connect(func(_t): _sync_form_to_controller())
    _day_plus_btn = Button.new(); _day_plus_btn.name = "DayPlusButton"; _day_plus_btn.text = "+1日"; _day_plus_btn.custom_minimum_size = Vector2(54, 0)
    _day_plus_btn.pressed.connect(_on_day_plus_pressed)
    day_row.add_child(_day_edit); day_row.add_child(_day_plus_btn)
    basic_grid.add_child(day_l); basic_grid.add_child(day_row)

    var sc_l := Label.new(); sc_l.text = "scope_id"
    _scope_edit = LineEdit.new(); _scope_edit.name = "ScopeEdit"; _scope_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _scope_edit.text_changed.connect(func(_t): _sync_form_to_controller())
    basic_grid.add_child(sc_l); basic_grid.add_child(_scope_edit)

    _add_section_header(left_v, "3. イベント実行・模擬効果設定")
    _draw_btn = Button.new()
    _draw_btn.name = "DrawButton"
    _draw_btn.text = "通常抽選を実行 (begin)"
    _draw_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _draw_btn.pressed.connect(_on_draw_pressed)
    left_v.add_child(_draw_btn)

    _force_opt = OptionButton.new()
    _force_opt.name = "ForceEventOption"
    _force_opt.clip_text = true
    _force_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    left_v.add_child(_force_opt)

    _force_btn = Button.new()
    _force_btn.name = "ForceButton"
    _force_btn.text = "選択イベントを強制発生 (force_id)"
    _force_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _force_btn.pressed.connect(_on_force_pressed)
    left_v.add_child(_force_btn)

    _mock_reject_chk = CheckBox.new()
    _mock_reject_chk.name = "MockRejectCheck"
    _mock_reject_chk.text = "模擬効果を一括拒否する (begin時固定)"
    _mock_reject_chk.clip_text = true
    _mock_reject_chk.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _mock_reject_chk.toggled.connect(func(_b): _sync_form_to_controller())
    left_v.add_child(_mock_reject_chk)

    _mock_reason_edit = LineEdit.new()
    _mock_reason_edit.name = "MockReasonEdit"
    _mock_reason_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _mock_reason_edit.text = "mock_rejected"
    _mock_reason_edit.placeholder_text = "拒否理由 (空欄不可)"
    _mock_reason_edit.text_changed.connect(func(_t): _sync_form_to_controller())
    left_v.add_child(_mock_reason_edit)

    _details_toggle_btn = CheckButton.new()
    _details_toggle_btn.name = "DetailsToggle"
    _details_toggle_btn.text = "詳細Context項目 (省略切替可)"
    _details_toggle_btn.clip_text = true
    _details_toggle_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _details_toggle_btn.button_pressed = false
    _details_toggle_btn.toggled.connect(func(b): _details_box.visible = b)
    left_v.add_child(_details_toggle_btn)

    _details_box = VBoxContainer.new()
    _details_box.name = "DetailsBox"
    _details_box.visible = false
    _details_box.add_theme_constant_override("separation", 4)
    left_v.add_child(_details_box)

    for opt_k in ["city_id", "route_id", "escort_count", "money", "reputation", "convoy_condition", "world_tags", "escort_traits", "flags"]:
        var row := HBoxContainer.new()
        row.add_theme_constant_override("separation", 4)
        var chk := CheckBox.new()
        chk.name = "Chk_%s" % opt_k
        chk.text = opt_k
        chk.custom_minimum_size = Vector2(145, 0)
        var ed := LineEdit.new()
        ed.name = "Edit_%s" % opt_k
        ed.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        chk.toggled.connect(func(b):
            ed.editable = b and (not _controller.is_active_phase()) and (not _controller.is_halted())
            _sync_form_to_controller()
        )
        ed.text_changed.connect(func(_t): _sync_form_to_controller())
        row.add_child(chk); row.add_child(ed)
        _details_box.add_child(row)
        _optional_controls[opt_k] = {"chk": chk, "edit": ed}

    # --- CENTER PANEL (Event Presentation Stage) ---
    var center_panel := PanelContainer.new()
    center_panel.name = "CenterStage"
    center_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    center_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
    center_panel.size_flags_stretch_ratio = 2.0
    center_panel.custom_minimum_size = Vector2(460, 0)
    cols.add_child(center_panel)

    _presentation_host = Control.new()
    _presentation_host.name = "PresentationHost"
    _presentation_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _presentation_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
    center_panel.add_child(_presentation_host)

    _center_idle_box = VBoxContainer.new()
    _center_idle_box.set_anchors_preset(Control.PRESET_FULL_RECT)
    _center_idle_box.alignment = BoxContainer.ALIGNMENT_CENTER
    _presentation_host.add_child(_center_idle_box)

    _center_idle_label = Label.new()
    _center_idle_label.name = "CenterIdleLabel"
    _center_idle_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    _center_idle_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    _center_idle_label.add_theme_font_size_override("font_size", 16)
    _center_idle_box.add_child(_center_idle_label)

    _presentation = PresentationScene.instantiate()
    _presentation.name = "EventPresentation"
    _presentation_host.add_child(_presentation)

    # --- RIGHT PANEL (Checkpoint, Logs, Spoiler Diagnostics) ---
    var right_panel := PanelContainer.new()
    right_panel.name = "RightPanel"
    right_panel.custom_minimum_size = Vector2(360, 0)
    right_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
    var rsb := StyleBoxFlat.new()
    rsb.bg_color = Color(0.14, 0.16, 0.20, 1.0)
    rsb.border_color = Color(0.32, 0.36, 0.44)
    rsb.set_border_width_all(1)
    rsb.set_corner_radius_all(4)
    rsb.set_content_margin_all(8)
    right_panel.add_theme_stylebox_override("panel", rsb)
    cols.add_child(right_panel)

    var right_v := VBoxContainer.new()
    right_v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    right_v.size_flags_vertical = Control.SIZE_EXPAND_FILL
    right_v.add_theme_constant_override("separation", 6)
    right_panel.add_child(right_v)

    _add_section_header(right_v, "4. 試験用チェックポイント（メモ保存）")
    var cp_warn := Label.new()
    cp_warn.text = "※復元時は現在の進行状態・Mock台帳を巻き戻します（本番セーブ無関係）"
    cp_warn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    cp_warn.add_theme_color_override("font_color", Color(0.85, 0.78, 0.58))
    cp_warn.add_theme_font_size_override("font_size", 12)
    right_v.add_child(cp_warn)

    _cp_status_label = Label.new()
    _cp_status_label.name = "CheckpointStatusLabel"
    right_v.add_child(_cp_status_label)

    var cp_row := HBoxContainer.new()
    cp_row.add_theme_constant_override("separation", 6)
    right_v.add_child(cp_row)

    _cp_save_btn = Button.new()
    _cp_save_btn.name = "CheckpointSaveButton"
    _cp_save_btn.text = "保存"
    _cp_save_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _cp_save_btn.pressed.connect(_on_save_checkpoint_pressed)
    cp_row.add_child(_cp_save_btn)

    _cp_restore_btn = Button.new()
    _cp_restore_btn.name = "CheckpointRestoreButton"
    _cp_restore_btn.text = "復元（巻戻し）"
    _cp_restore_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _cp_restore_btn.pressed.connect(_on_restore_checkpoint_pressed)
    cp_row.add_child(_cp_restore_btn)

    _add_section_header(right_v, "5. 実行ログ（最新200件・コピー可）")
    _log_view = TextEdit.new()
    _log_view.name = "LogView"
    _log_view.editable = false
    _log_view.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
    _log_view.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _log_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
    _log_view.custom_minimum_size = Vector2(0, 180)
    right_v.add_child(_log_view)

    _diag_toggle_btn = CheckButton.new()
    _diag_toggle_btn.name = "DiagnosticsToggle"
    _diag_toggle_btn.text = "診断（ネタバレあり）"
    _diag_toggle_btn.button_pressed = false
    _diag_toggle_btn.toggled.connect(func(_b): _refresh_diagnostics())
    right_v.add_child(_diag_toggle_btn)

    _diag_view = TextEdit.new()
    _diag_view.name = "DiagnosticsView"
    _diag_view.editable = false
    _diag_view.visible = false
    _diag_view.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
    _diag_view.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _diag_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
    _diag_view.custom_minimum_size = Vector2(0, 140)
    right_v.add_child(_diag_view)

    # エラー停止時のみ使う破棄確認ダイアログ
    _halt_dialog = ConfirmationDialog.new()
    _halt_dialog.title = "停止セッションの破棄確認"
    _halt_dialog.dialog_text = "エラーで停止した現在のセッションを破棄し、新規セッションを開始しますか？"
    _halt_dialog.confirmed.connect(_on_halt_discard_confirmed)
    add_child(_halt_dialog)


func _add_section_header(parent: Control, text: String) -> void:
    var lbl := Label.new()
    lbl.text = text
    lbl.add_theme_color_override("font_color", Color(0.75, 0.87, 1.0))
    lbl.add_theme_font_size_override("font_size", 15)
    parent.add_child(lbl)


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
