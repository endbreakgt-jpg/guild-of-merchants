extends RefCounted
## EV-1b Event Lab コントローラ
##
## 責務:
## - EV-1a の Catalog / EventRunner / EventMockAdapter を所有・駆動する。
## - セッション初期化、コンテキスト厳格検証、プリセット、自動連番 trigger_id、
##   effect_pending 自動処理、操作ログ（上限200）、ネタバレ分離診断、
##   メモリ上の試験チェックポイント保存・復元を提供する。
## - 抽選・条件評価・効果処理の独自再実装は行わない。

const U = preload("res://scripts/events/event_util.gd")
const Cond = preload("res://scripts/events/event_conditions.gd")
const Catalog = preload("res://scripts/events/event_catalog.gd")
const MockAdapter = preload("res://scripts/events/event_mock_adapter.gd")
const Runner = preload("res://scripts/events/event_runner.gd")

const DEFAULT_CATALOG_PATH := "res://data/events/fixtures/ev1a_events.json"
const SHOWCASE_CATALOG_PATH := "res://data/events/fixtures/ev1b/ev1b_presentation_fixture.json"
const STAGE_CATALOG_PATH := "res://data/events/fixtures/ev1c1/ev1c1_stage_fixture.json"
const MAX_LOGS := 200

signal state_changed
signal log_added(entry: String)
signal error_reported(code: String, message: String)

var _catalog_path: String = DEFAULT_CATALOG_PATH
var _catalog: Dictionary = {}
var _catalog_loaded: bool = false
var _catalog_warnings: Array = []

var _runner: Variant = null
var _mock: Variant = null

var _travel_seed_str: String = "12345"
var _personal_seed_str: String = "67890"
var _next_trigger_seq: int = 1
var _cursor_line: int = 0

var _mock_reject_enabled: bool = false
var _mock_reject_reason: String = "mock_rejected"

var _halted_error: bool = false
var _last_error: Dictionary = {"code": "", "message": ""}
var _status_note: String = "未初期化"

var _logs: Array[String] = []
var _checkpoint: Variant = null

var _form_state: Dictionary = {}


func _init() -> void:
    _form_state = create_default_form()


static func create_default_form() -> Dictionary:
    return {
        "category": "travel",
        "none_weight": "0",
        "day": "10",
        "scope_id": "route_01_02",
        "city_id": {"enabled": true, "value": "city_01"},
        "route_id": {"enabled": true, "value": "route_01_02"},
        "escort_count": {"enabled": true, "value": "1"},
        "money": {"enabled": true, "value": "500"},
        "reputation": {"enabled": true, "value": "10"},
        "convoy_condition": {"enabled": true, "value": "90"},
        "world_tags": {"enabled": true, "value": "festival"},
        "escort_traits": {"enabled": true, "value": "veteran"},
        "flags": {"enabled": true, "value": ""},
    }


func initialize_session(catalog_path: String = DEFAULT_CATALOG_PATH, travel_seed_str: String = "12345", personal_seed_str: String = "67890") -> Dictionary:
    if _runner != null and is_active_phase():
        var r := U.err("session_reset_locked", "イベント進行中は新規セッション開始できません（フェーズ: %s）" % get_phase())
        _record_error(r)
        return r

    var ts_res := U.string_to_int64(travel_seed_str)
    if not ts_res.ok:
        var r := U.err("invalid_travel_seed", "travel_seed は 64bit 十進整数で入力してください")
        _record_error(r)
        return r
    var ps_res := U.string_to_int64(personal_seed_str)
    if not ps_res.ok:
        var r := U.err("invalid_personal_seed", "personal_seed は 64bit 十進整数で入力してください")
        _record_error(r)
        return r

    var cat_res := Catalog.load_from_json_file(catalog_path)
    if not cat_res.ok:
        _catalog_loaded = false
        _catalog = {}
        _runner = null
        _mock = null
        var r := U.err(cat_res.code, "カタログ読込失敗: %s" % cat_res.message)
        _record_error(r)
        _append_log("ERROR [%s] %s" % [r.code, r.message])
        state_changed.emit()
        return r

    var new_runner := Runner.new()
    var setup_res := new_runner.setup(cat_res.catalog, ts_res.value, ps_res.value)
    if not setup_res.ok:
        var r := U.err(setup_res.code, setup_res.message)
        _record_error(r)
        return r

    var new_mock := MockAdapter.new()

    _catalog_path = catalog_path
    _catalog = cat_res.catalog
    _catalog_loaded = true
    _catalog_warnings = cat_res.warnings.duplicate()
    _runner = new_runner
    _mock = new_mock
    _travel_seed_str = travel_seed_str
    _personal_seed_str = personal_seed_str
    _next_trigger_seq = 1
    _cursor_line = 0
    _halted_error = false
    _last_error = {"code": "", "message": ""}
    _checkpoint = null
    _logs.clear()
    _status_note = "セッション開始（Runner/Mock/履歴/採番/チェックポイントを初期化）"
    _append_log("SESSION INIT: catalog=%s travel_seed=%s personal_seed=%s (Runner/Mock/履歴/採番初期化)" % [
        _catalog_path.get_file(), _travel_seed_str, _personal_seed_str
    ])
    for w in _catalog_warnings:
        _append_log("CATALOG WARN: %s" % String(w))
    state_changed.emit()
    return U.ok()


func discard_halted_session(confirmed: bool) -> Dictionary:
    if not confirmed:
        return U.err("confirmation_required", "破棄の確認が必要です")
    if not _halted_error:
        return U.err("not_halted", "停止エラー状態ではありません")
    _runner = null
    _halted_error = false
    return initialize_session(_catalog_path, _travel_seed_str, _personal_seed_str)


func is_catalog_loaded() -> bool:
    return _catalog_loaded and _runner != null


func is_halted() -> bool:
    return _halted_error


func is_active_phase() -> bool:
    var ph := get_phase()
    return ph == "intro_pending" or ph == "choice_pending" or ph == "effect_pending" or ph == "result_pending"


func can_begin_event() -> bool:
    if not is_catalog_loaded() or _halted_error:
        return false
    var ph := get_phase()
    return ph == "idle" or ph == "completed"


func get_phase() -> String:
    if _runner == null:
        return "uninitialized"
    return _runner.get_phase()


func get_cursor_line() -> int:
    return _cursor_line


func get_current_trigger_id() -> String:
    return "lab_trig_%04d" % _next_trigger_seq


func get_next_trigger_seq() -> int:
    return _next_trigger_seq


func get_catalog_path() -> String:
    return _catalog_path


func get_catalog_warnings() -> Array:
    return _catalog_warnings.duplicate()


func get_event_ids() -> Array[String]:
    var out: Array[String] = []
    if _catalog_loaded and _catalog.has("event_ids_sorted"):
        for eid in _catalog["event_ids_sorted"]:
            out.append(String(eid))
    return out


func get_event_summary(event_id: String) -> Dictionary:
    if not _catalog_loaded or not _catalog["events"].has(event_id):
        return {}
    var ev: Dictionary = _catalog["events"][event_id]
    return {
        "id": ev["id"],
        "category": ev["category"],
        "layer": ev["layer"],
        "tier": ev["tier"],
        "weight": ev["weight"],
        "cooldown_days": ev["cooldown_days"],
    }


func get_form_state() -> Dictionary:
    return U.deep_copy(_form_state)


func set_form_state(form: Dictionary) -> Dictionary:
    if is_active_phase() or _halted_error:
        return U.err("input_locked", "進行中は条件設定を変更できません")
    var fv := validate_form_structure(form)
    if not fv.ok:
        _record_error(fv)
        return fv
    _form_state = U.deep_copy(form)
    return U.ok()


func set_mock_reject_mode(enabled: bool, reason: String = "mock_rejected") -> Dictionary:
    if is_active_phase() or _halted_error:
        return U.err("input_locked", "進行中は模擬拒否設定を変更できません")
    _mock_reject_enabled = enabled
    _mock_reject_reason = reason
    if enabled and reason.strip_edges() == "":
        var r := U.err("invalid_reject_reason", "模擬拒否理由を入力してください")
        _record_error(r)
        return r
    return U.ok()


func get_mock_reject_config() -> Dictionary:
    return {"enabled": _mock_reject_enabled, "reason": _mock_reject_reason}


func apply_preset(preset_name: String) -> Dictionary:
    if is_active_phase() or _halted_error:
        return U.err("input_locked", "進行中はプリセットを変更できません")
    match preset_name:
        "escort_on":
            _form_state["category"] = "travel"
            _form_state["escort_count"] = {"enabled": true, "value": "1"}
            _form_state["escort_traits"] = {"enabled": true, "value": "veteran"}
        "escort_off":
            _form_state["category"] = "travel"
            _form_state["escort_count"] = {"enabled": true, "value": "0"}
            _form_state["escort_traits"] = {"enabled": true, "value": ""}
        "festival_on":
            _form_state["category"] = "personal"
            _form_state["world_tags"] = {"enabled": true, "value": "festival"}
        "festival_off":
            _form_state["category"] = "personal"
            _form_state["world_tags"] = {"enabled": true, "value": ""}
        _:
            return U.err("unknown_preset", "未知プリセット: %s" % preset_name)
    _status_note = "プリセット適用: %s（seed・履歴・day維持）" % preset_name
    _append_log("PRESET: %s" % preset_name)
    state_changed.emit()
    return U.ok()


func increment_day(delta: int = 1) -> Dictionary:
    if is_active_phase() or _halted_error:
        return U.err("input_locked", "進行中は日付を変更できません")
    var r := _parse_strict_int(String(_form_state.get("day", "0")), 0, U.INT32_MAX)
    if not r.ok:
        return U.err("invalid_day", "day が不正なため加算できません")
    var next_day: int = r.value + delta
    if next_day < 0 or next_day > U.INT32_MAX:
        return U.err("invalid_day", "day の範囲外です")
    _form_state["day"] = str(next_day)
    state_changed.emit()
    return U.ok({"day": next_day})


static func validate_form_structure(form) -> Dictionary:
    if typeof(form) != TYPE_DICTIONARY:
        return U.err("invalid_form", "form は Dictionary である必要があります")
    var expected_keys := [
        "category", "none_weight", "day", "scope_id",
        "city_id", "route_id", "escort_count", "money",
        "reputation", "convoy_condition", "world_tags", "escort_traits", "flags"
    ]
    var ek := U.check_exact_keys(form, expected_keys)
    if ek != "":
        return U.err("invalid_form", "form 構造不正: %s" % ek)
    for bk in ["category", "none_weight", "day", "scope_id"]:
        if typeof(form[bk]) != TYPE_STRING:
            return U.err("invalid_form", "form.%s は文字列である必要があります" % bk)
    for ok_key in ["city_id", "route_id", "escort_count", "money", "reputation", "convoy_condition", "world_tags", "escort_traits", "flags"]:
        var ent = form[ok_key]
        if typeof(ent) != TYPE_DICTIONARY:
            return U.err("invalid_form", "form.%s は Dictionary である必要があります" % ok_key)
        var eek := U.check_exact_keys(ent, ["enabled", "value"])
        if eek != "":
            return U.err("invalid_form", "form.%s 構造不正: %s" % [ok_key, eek])
        if typeof(ent["enabled"]) != TYPE_BOOL:
            return U.err("invalid_form", "form.%s.enabled は bool である必要があります" % ok_key)
        if typeof(ent["value"]) != TYPE_STRING:
            return U.err("invalid_form", "form.%s.value は文字列である必要があります" % ok_key)
    return U.ok()


func build_context_from_form(form = null) -> Dictionary:
    var src: Variant = _form_state if form == null else form
    var fv := validate_form_structure(src)
    if not fv.ok:
        return fv
    var src_d: Dictionary = src

    var cat: String = src_d["category"]
    if cat != "travel" and cat != "personal":
        return U.err("invalid_category", "category は travel または personal を選択してください")

    var nw_r := _parse_strict_int(src_d["none_weight"], 0, 1000000)
    if not nw_r.ok:
        return U.err("invalid_none_weight", "none_weight は 0〜1000000 の整数で入力してください")

    var day_r := _parse_strict_int(src_d["day"], 0, U.INT32_MAX)
    if not day_r.ok:
        return U.err("invalid_day", "day は 0 以上の整数で入力してください")

    var scope_id: String = src_d["scope_id"]
    if scope_id == "":
        return U.err("invalid_scope_id", "scope_id は空にできません")

    var ctx := {
        "day": day_r.value,
        "scope_id": scope_id,
    }

    for sk in ["city_id", "route_id"]:
        var ent: Dictionary = src_d[sk]
        if ent["enabled"]:
            ctx[sk] = ent["value"]

    var ec_ent: Dictionary = src_d["escort_count"]
    if ec_ent["enabled"]:
        var ec_r := _parse_strict_int(ec_ent["value"], 0, U.INT32_MAX)
        if not ec_r.ok:
            return U.err("invalid_escort_count", "escort_count は 0 以上の整数で入力してください")
        ctx["escort_count"] = ec_r.value

    var m_ent: Dictionary = src_d["money"]
    if m_ent["enabled"]:
        var m_r := _parse_strict_number(m_ent["value"], true)
        if not m_r.ok:
            return U.err("invalid_money", "money は 0 以上の有限数値で入力してください")
        ctx["money"] = m_r.value

    for nk in ["reputation", "convoy_condition"]:
        var n_ent: Dictionary = src_d[nk]
        if n_ent["enabled"]:
            var n_r := _parse_strict_number(n_ent["value"], false)
            if not n_r.ok:
                return U.err("invalid_%s" % nk, "%s は有限数値で入力してください" % nk)
            ctx[nk] = n_r.value

    for ak in ["world_tags", "escort_traits", "flags"]:
        var a_ent: Dictionary = src_d[ak]
        if a_ent["enabled"]:
            ctx[ak] = _parse_tag_csv(a_ent["value"])

    var cv := Cond.validate_context(ctx)
    if not cv.ok:
        return cv
    return U.ok({
        "category": cat,
        "none_weight": nw_r.value,
        "context": cv.context,
    })


func trigger_draw() -> Dictionary:
    return _begin_internal(null)


func trigger_forced(event_id: String) -> Dictionary:
    if event_id == "":
        var r := U.err("invalid_force_id", "強制発生イベントIDを選択してください")
        _record_error(r)
        return r
    return _begin_internal(event_id)


func _begin_internal(force_id) -> Dictionary:
    if not can_begin_event():
        var r := U.err("begin_locked", "現在は新規イベント開始できません（状態: %s）" % get_phase())
        _record_error(r)
        return r

    var built := build_context_from_form()
    if not built.ok:
        _record_error(built)
        _append_log("INPUT REJECTED [%s] %s" % [built.code, built.message])
        state_changed.emit()
        return built

    if _mock_reject_enabled and _mock_reject_reason.strip_edges() == "":
        var rr := U.err("invalid_reject_reason", "模擬拒否理由が空です")
        _record_error(rr)
        return rr

    # begin時点で模擬拒否設定を固定しMockAdapterへ反映
    _mock.set_reject_mode(_mock_reject_enabled, _mock_reject_reason)

    var trig_id := get_current_trigger_id()
    var b: Dictionary = _runner.begin(trig_id, built.category, built.context, built.none_weight, force_id)
    if not b.ok:
        _record_error(b)
        _append_log("BEGIN REJECTED (%s): [%s] %s" % [trig_id, b.code, b.message])
        state_changed.emit()
        return b

    # 受理されたため非乱数連番を進行
    _next_trigger_seq += 1
    _cursor_line = 0
    _last_error = {"code": "", "message": ""}

    var mode_label := "FORCE(%s)" % String(force_id) if force_id != null else "DRAW"
    if b.outcome == "none":
        _status_note = "イベントなし（NONE / %s）" % trig_id
        _append_log("ACCEPT %s [%s]: NONE (instance=%s, trigger維持次=%s)" % [
            trig_id, mode_label, b.instance_id, get_current_trigger_id()
        ])
        state_changed.emit()
        return b

    _append_log("ACCEPT %s [%s]: event=%s instance=%s phase=%s" % [
        trig_id, mode_label, b.event_id, b.instance_id, b.phase
    ])

    if b.phase == "effect_pending":
        var eff_r := _process_effect_pending()
        if not eff_r.ok:
            return eff_r

    _status_note = "実行中: %s (%s)" % [b.event_id, get_phase()]
    state_changed.emit()
    return b


func advance_or_confirm_intro() -> Dictionary:
    if _halted_error or get_phase() != "intro_pending":
        var r := U.err("invalid_phase", "intro_pending ではありません")
        _record_error(r)
        return r
    var gv: Dictionary = _runner.get_view()
    if not gv.ok:
        _enter_halt(gv.code, gv.message)
        return gv
    var lines: Array = gv.view.get("intro_lines", [])
    if _cursor_line < lines.size() - 1:
        _cursor_line += 1
        state_changed.emit()
        return U.ok({"phase": "intro_pending", "line_index": _cursor_line})

    var cr: Dictionary = _runner.confirm_intro()
    if not cr.ok:
        _record_error(cr)
        _append_log("CONFIRM_INTRO ERROR [%s] %s" % [cr.code, cr.message])
        state_changed.emit()
        return cr

    _cursor_line = 0
    _append_log("INTRO CONFIRMED -> phase=%s" % cr.phase)
    if cr.phase == "effect_pending":
        var eff_r := _process_effect_pending()
        if not eff_r.ok:
            return eff_r
    _status_note = "フェーズ: %s" % get_phase()
    state_changed.emit()
    return cr


func select_choice(choice_id: String) -> Dictionary:
    if _halted_error or get_phase() != "choice_pending":
        var r := U.err("invalid_phase", "choice_pending ではありません")
        _record_error(r)
        return r

    var cr: Dictionary = _runner.choose(choice_id)
    if not cr.ok:
        _record_error(cr)
        _append_log("CHOOSE REJECTED (%s) [%s] %s" % [choice_id, cr.code, cr.message])
        state_changed.emit()
        return cr

    _cursor_line = 0
    _append_log("CHOICE SELECTED: %s -> phase=%s" % [choice_id, cr.phase])
    if cr.phase == "effect_pending":
        var eff_r := _process_effect_pending()
        if not eff_r.ok:
            return eff_r
    _status_note = "フェーズ: %s" % get_phase()
    state_changed.emit()
    return cr


func advance_or_ack_result() -> Dictionary:
    if _halted_error or get_phase() != "result_pending":
        var r := U.err("invalid_phase", "result_pending ではありません")
        _record_error(r)
        return r
    var gv: Dictionary = _runner.get_view()
    if not gv.ok:
        _enter_halt(gv.code, gv.message)
        return gv
    var view: Dictionary = gv.view
    var status := String(view.get("effect_status", ""))
    var lines: Array = view.get("result_lines", [])
    if status != "rejected" and _cursor_line < lines.size() - 1:
        _cursor_line += 1
        state_changed.emit()
        return U.ok({"phase": "result_pending", "line_index": _cursor_line})

    var ar: Dictionary = _runner.ack_result()
    if not ar.ok:
        _record_error(ar)
        _append_log("ACK_RESULT ERROR [%s] %s" % [ar.code, ar.message])
        state_changed.emit()
        return ar

    _cursor_line = 0
    _status_note = "完了（次試行可能）"
    _append_log("RESULT ACK -> completed (applied_count=%d)" % _mock.get_applied_count())
    state_changed.emit()
    return ar


func _process_effect_pending() -> Dictionary:
    var req_res: Dictionary = _runner.get_effect_request()
    if not req_res.ok:
        _enter_halt(req_res.code, req_res.message)
        return req_res
    var req: Dictionary = req_res.request
    var app_res: Dictionary = _mock.apply_request(req)
    if not app_res.ok:
        _enter_halt(app_res.code, app_res.message)
        return app_res
    var receipt: Dictionary = app_res.receipt
    var sub_res: Dictionary = _runner.submit_effect_result(receipt)
    if not sub_res.ok:
        _enter_halt(sub_res.code, sub_res.message)
        return sub_res

    _cursor_line = 0
    if receipt["status"] == "applied":
        _append_log("EFFECT APPLIED: req=%s outcome=%s effects=%d (mock_applied_total=%d)" % [
            receipt["request_id"], req["outcome_id"], receipt["applied_effects"].size(), _mock.get_applied_count()
        ])
    else:
        _append_log("EFFECT REJECTED: req=%s reason=%s (mock_applied_total=%d)" % [
            receipt["request_id"], receipt["reason"], _mock.get_applied_count()
        ])
    return U.ok({"receipt": receipt})


func get_current_view() -> Dictionary:
    if not is_catalog_loaded():
        return {"phase": "uninitialized"}
    var gv: Dictionary = _runner.get_view()
    if not gv.ok:
        return {"phase": "error", "code": gv.code, "message": gv.message}
    return gv.view


func get_applied_count() -> int:
    if _mock == null:
        return 0
    return _mock.get_applied_count()


func has_checkpoint() -> bool:
    return _checkpoint != null


func save_checkpoint() -> Dictionary:
    if not is_catalog_loaded() or _halted_error:
        var r := U.err("checkpoint_unavailable", "実行器未初期化または停止中のため保存できません")
        _record_error(r)
        return r
    var ph := get_phase()
    if ph == "effect_pending":
        var r := U.err("checkpoint_invalid_phase", "effect_pending 中はチェックポイント保存できません")
        _record_error(r)
        return r
    if _mock_reject_enabled and _mock_reject_reason.strip_edges() == "":
        var rr := U.err("invalid_reject_reason", "模擬拒否理由が空のため保存できません")
        _record_error(rr)
        return rr
    var fv := validate_form_structure(_form_state)
    if not fv.ok:
        _record_error(fv)
        return fv
    var ctx_r := build_context_from_form(_form_state)
    if not ctx_r.ok:
        _record_error(ctx_r)
        return ctx_r

    var exp_r: Dictionary = _runner.export_state()
    if not exp_r.ok:
        _record_error(exp_r)
        return exp_r
    var exp_m: Dictionary = _mock.export_state()

    var raw_cp := {
        "schema_version": 1,
        "runner_state": exp_r.state,
        "mock_state": exp_m,
        "lab_meta": {
            "catalog_path": _catalog_path,
            "catalog_digest": _catalog["digest"],
            "travel_seed": _travel_seed_str,
            "personal_seed": _personal_seed_str,
            "next_trigger_seq": _next_trigger_seq,
            "cursor_line": _cursor_line,
            "reject_effects": _mock_reject_enabled,
            "reject_reason": _mock_reject_reason,
            "form": U.deep_copy(_form_state),
        },
    }
    var json_text := JSON.stringify(raw_cp)
    var parsed = JSON.parse_string(json_text)
    if typeof(parsed) != TYPE_DICTIONARY:
        var r := U.err("checkpoint_serialize_failed", "チェックポイントのJSON往復に失敗しました")
        _record_error(r)
        return r

    _checkpoint = parsed
    _status_note = "チェックポイント保存済み（phase=%s, line=%d, next_trig=%s）" % [
        ph, _cursor_line, get_current_trigger_id()
    ]
    _append_log("CHECKPOINT SAVED: phase=%s line=%d next_trig=%s applied=%d" % [
        ph, _cursor_line, get_current_trigger_id(), _mock.get_applied_count()
    ])
    state_changed.emit()
    return U.ok()


func restore_checkpoint(override_data = null) -> Dictionary:
    var src = _checkpoint if override_data == null else override_data
    if src == null:
        var r := U.err("no_checkpoint", "保存されたチェックポイントがありません")
        _record_error(r)
        return r
    if typeof(src) != TYPE_DICTIONARY:
        var r := U.err("checkpoint_invalid", "チェックポイント形式が不正です")
        _record_error(r)
        return r
    var ek := U.check_exact_keys(src, ["schema_version", "runner_state", "mock_state", "lab_meta"])
    if ek != "":
        var r := U.err("checkpoint_invalid", "checkpoint %s" % ek)
        _record_error(r)
        return r
    var sv := U.to_int_strict(src["schema_version"], 1, 1)
    if not sv.ok:
        var r := U.err("checkpoint_invalid", "未対応チェックポイント schema_version")
        _record_error(r)
        return r

    var meta = src["lab_meta"]
    if typeof(meta) != TYPE_DICTIONARY:
        var r := U.err("checkpoint_invalid", "lab_meta must be Dictionary")
        _record_error(r)
        return r
    var mek := U.check_exact_keys(meta, [
        "catalog_path", "catalog_digest", "travel_seed", "personal_seed",
        "next_trigger_seq", "cursor_line", "reject_effects", "reject_reason", "form"
    ])
    if mek != "":
        var r := U.err("checkpoint_invalid", "lab_meta %s" % mek)
        _record_error(r)
        return r
    if typeof(meta["catalog_path"]) != TYPE_STRING or typeof(meta["catalog_digest"]) != TYPE_STRING:
        var r := U.err("checkpoint_invalid", "catalog_path/catalog_digest は文字列である必要があります")
        _record_error(r)
        return r
    if not _catalog_loaded or meta["catalog_digest"] != _catalog["digest"] or meta["catalog_path"] != _catalog_path:
        var r := U.err("checkpoint_catalog_mismatch", "現在のカタログ情報とチェックポイントが一致しません")
        _record_error(r)
        return r

    if typeof(meta["travel_seed"]) != TYPE_STRING or typeof(meta["personal_seed"]) != TYPE_STRING:
        var r := U.err("checkpoint_invalid", "seed情報は文字列である必要があります")
        _record_error(r)
        return r
    var ts_r := U.string_to_int64(meta["travel_seed"])
    var ps_r := U.string_to_int64(meta["personal_seed"])
    if not ts_r.ok or not ps_r.ok:
        var r := U.err("checkpoint_invalid", "seed情報が不正です")
        _record_error(r)
        return r
    var seq_r := U.to_int_strict(meta["next_trigger_seq"], 1, U.INT32_MAX)
    var cur_r := U.to_int_strict(meta["cursor_line"], 0, U.INT32_MAX)
    if not seq_r.ok or not cur_r.ok:
        var r := U.err("checkpoint_invalid", "next_trigger_seq または cursor_line が不正です")
        _record_error(r)
        return r
    if typeof(meta["reject_effects"]) != TYPE_BOOL or typeof(meta["reject_reason"]) != TYPE_STRING:
        var r := U.err("checkpoint_invalid", "reject設定の型が不正です")
        _record_error(r)
        return r
    if bool(meta["reject_effects"]) and String(meta["reject_reason"]).strip_edges() == "":
        var r := U.err("checkpoint_invalid", "reject_effects 有効時の reject_reason が空です")
        _record_error(r)
        return r

    # 入力フォーム構造・型・内容を事前検証（null・空辞書・不正構造の代替を禁止）
    var form_struct := validate_form_structure(meta["form"])
    if not form_struct.ok:
        var r := U.err("checkpoint_invalid_form", "復元form構造が不正です: %s" % form_struct.message)
        _record_error(r)
        return r
    var form_check := build_context_from_form(meta["form"])
    if not form_check.ok:
        var r := U.err("checkpoint_invalid_form", "復元form入力が不正です: %s" % form_check.message)
        _record_error(r)
        return r

    var tmp_runner := Runner.new()
    var setup_res := tmp_runner.setup(_catalog, ts_r.value, ps_r.value)
    if not setup_res.ok:
        _record_error(setup_res)
        return setup_res
    var imp_r := tmp_runner.import_state(src["runner_state"])
    if not imp_r.ok:
        _record_error(imp_r)
        _append_log("RESTORE REJECTED (runner): [%s] %s" % [imp_r.code, imp_r.message])
        state_changed.emit()
        return imp_r

    var tmp_mock := MockAdapter.new()
    var imp_m := tmp_mock.import_state(src["mock_state"])
    if not imp_m.ok:
        _record_error(imp_m)
        _append_log("RESTORE REJECTED (mock): [%s] %s" % [imp_m.code, imp_m.message])
        state_changed.emit()
        return imp_m

    var restored_phase: String = tmp_runner.get_phase()
    if restored_phase == "effect_pending":
        var r := U.err("checkpoint_invalid_phase", "effect_pending 状態の復元は試験チェックポイント対象外です")
        _record_error(r)
        return r

    # --- 相互整合性検証 (R-01) ---
    var r_dbg: Dictionary = tmp_runner.get_debug_state()
    var rng_dbg: Dictionary = r_dbg["rng"]
    if String(rng_dbg["travel"]["seed"]) != meta["travel_seed"] or String(rng_dbg["personal"]["seed"]) != meta["personal_seed"]:
        var r := U.err("checkpoint_seed_mismatch", "lab_meta と Runner の seed が一致しません")
        _record_error(r)
        return r
    if seq_r.value != int(r_dbg["counter"]) + 1:
        var r := U.err("checkpoint_counter_mismatch", "next_trigger_seq (%d) が Runner counter+1 (%d) と一致しません" % [seq_r.value, int(r_dbg["counter"]) + 1])
        _record_error(r)
        return r

    var m_state: Dictionary = tmp_mock.export_state()
    var m_records: Dictionary = m_state["records"]
    var act: Dictionary = r_dbg["active"]
    if restored_phase == "idle":
        if not m_records.is_empty() or int(m_state["applied_count"]) != 0:
            var r := U.err("checkpoint_mock_mismatch", "idle 状態で模擬台帳に記録が存在します")
            _record_error(r)
            return r
    elif restored_phase == "intro_pending" or restored_phase == "choice_pending":
        var expected_req_id := "evreq_%s" % String(act["instance_id"])
        if m_records.has(expected_req_id):
            var r := U.err("checkpoint_mock_mismatch", "%s 状態で当該実行の模擬適用記録が既に存在します" % restored_phase)
            _record_error(r)
            return r
    elif restored_phase == "completed" and String(act["event_id"]) == "":
        var expected_none_req_id := "evreq_%s" % String(act["instance_id"])
        if m_records.has(expected_none_req_id):
            var r := U.err("checkpoint_mock_mismatch", "NONE 完了状態で当該実行の模擬適用記録が存在します")
            _record_error(r)
            return r
    elif (restored_phase == "result_pending" or restored_phase == "completed") and String(act["event_id"]) != "":
        var act_req: Dictionary = act["request"]
        var act_rec: Dictionary = act["receipt"]
        var req_id := String(act_req["request_id"])
        if not m_records.has(req_id):
            var r := U.err("checkpoint_mock_mismatch", "結果状態に対応する模擬適用記録 (%s) が存在しません" % req_id)
            _record_error(r)
            return r
        var rec_entry: Dictionary = m_records[req_id]
        if not U.deep_equal(rec_entry["request"], act_req) or not U.deep_equal(rec_entry["receipt"], act_rec):
            var r := U.err("checkpoint_mock_mismatch", "Runner と MockAdapter の要求/receipt が一致しません (%s)" % req_id)
            _record_error(r)
            return r

    var gv := tmp_runner.get_view()
    if not gv.ok:
        _record_error(gv)
        return gv
    var rview: Dictionary = gv.view
    var cursor: int = cur_r.value
    if restored_phase == "intro_pending":
        var lines: Array = rview.get("intro_lines", [])
        if cursor >= max(1, lines.size()):
            var r := U.err("checkpoint_cursor_oob", "cursor_line が intro 行数を超えています")
            _record_error(r)
            return r
    elif restored_phase == "result_pending":
        if String(rview.get("effect_status", "")) == "rejected":
            if cursor != 0:
                var r := U.err("checkpoint_cursor_oob", "rejected result の cursor_line は 0 である必要があります")
                _record_error(r)
                return r
        else:
            var rlines: Array = rview.get("result_lines", [])
            if cursor >= max(1, rlines.size()):
                var r := U.err("checkpoint_cursor_oob", "cursor_line が result 行数を超えています")
                _record_error(r)
                return r
    else:
        if cursor != 0:
            var r := U.err("checkpoint_cursor_oob", "phase %s の cursor_line は 0 である必要があります" % restored_phase)
            _record_error(r)
            return r

    # 一括置換（部分適用なし）
    _runner = tmp_runner
    _mock = tmp_mock
    _travel_seed_str = meta["travel_seed"]
    _personal_seed_str = meta["personal_seed"]
    _next_trigger_seq = seq_r.value
    _cursor_line = cursor
    _mock_reject_enabled = bool(meta["reject_effects"])
    _mock_reject_reason = meta["reject_reason"]
    _form_state = U.deep_copy(meta["form"])
    _halted_error = false
    _last_error = {"code": "", "message": ""}
    _status_note = "チェックポイント復元完了（phase=%s, line=%d）" % [restored_phase, _cursor_line]
    _append_log("CHECKPOINT RESTORED: phase=%s line=%d next_trig=%s applied=%d" % [
        restored_phase, _cursor_line, get_current_trigger_id(), _mock.get_applied_count()
    ])
    state_changed.emit()
    return U.ok()


func get_logs() -> Array[String]:
    return _logs.duplicate()


func get_status_summary() -> Dictionary:
    return {
        "catalog_loaded": _catalog_loaded,
        "catalog_path": _catalog_path,
        "phase": get_phase(),
        "cursor_line": _cursor_line,
        "next_trigger_id": get_current_trigger_id(),
        "travel_seed": _travel_seed_str,
        "personal_seed": _personal_seed_str,
        "applied_count": get_applied_count(),
        "halted": _halted_error,
        "last_error": U.deep_copy(_last_error),
        "status_note": _status_note,
        "has_checkpoint": has_checkpoint(),
    }


## 開発用「診断（ネタバレあり）」スナップショット。プレイヤー表示には渡さない。
func get_spoiler_diagnostics() -> Dictionary:
    if _runner == null or _mock == null:
        return {"initialized": false}
    return {
        "initialized": true,
        "runner_debug": _runner.get_debug_state(),
        "mock_state": _mock.export_state(),
        "next_trigger_seq": _next_trigger_seq,
        "cursor_line": _cursor_line,
    }


func record_presentation_warning(path: String, reason: String) -> void:
    _append_log("PORTRAIT WARN: %s (%s)" % [path, reason])


func record_stage_image_warning(slot: String, path: String, reason: String) -> void:
    _append_log("STAGE WARN [%s]: %s (%s)" % [slot, path, reason])


func _enter_halt(code: String, message: String) -> void:
    _halted_error = true
    _last_error = {"code": code, "message": message}
    _status_note = "エラー停止中（確認付き破棄で復帰可）: [%s]" % code
    _append_log("HALT ERROR [%s] %s" % [code, message])
    error_reported.emit(code, message)
    state_changed.emit()


func _record_error(res: Dictionary) -> void:
    _last_error = {"code": String(res.get("code", "")), "message": String(res.get("message", ""))}
    _status_note = "エラー: [%s] %s" % [_last_error.code, _last_error.message]
    error_reported.emit(_last_error.code, _last_error.message)


func _append_log(msg: String) -> void:
    _logs.append(msg)
    while _logs.size() > MAX_LOGS:
        _logs.remove_at(0)
    log_added.emit(msg)


static func _parse_strict_int(s: String, lo: int, hi: int) -> Dictionary:
    var re := RegEx.new()
    re.compile("^(0|-?[1-9][0-9]*)$")
    if s.length() > 20 or re.search(s) == null:
        return {"ok": false, "value": 0}
    var iv := s.to_int()
    if str(iv) != s or iv < lo or iv > hi:
        return {"ok": false, "value": 0}
    return {"ok": true, "value": iv}


static func _parse_strict_number(s: String, non_negative: bool) -> Dictionary:
    var re := RegEx.new()
    re.compile("^-?(0|[1-9][0-9]*)(\\.[0-9]+)?$")
    if s == "" or s == "-0" or s.length() > 32 or re.search(s) == null:
        return {"ok": false, "value": 0.0}
    var fv := s.to_float()
    if not is_finite(fv):
        return {"ok": false, "value": 0.0}
    if non_negative and fv < 0.0:
        return {"ok": false, "value": 0.0}
    return {"ok": true, "value": fv}


static func _parse_tag_csv(s: String) -> Array:
    var out: Array = []
    if s.strip_edges() == "":
        return out
    for part in s.split(",", false):
        var t := part.strip_edges()
        if t != "":
            out.append(t)
    return out
