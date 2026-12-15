extends RefCounted
## EV-1a 共通イベント実行器（隔離実装）
##
## - travel / personal の独立RNG（明示seed・状態保存復元）を保持。グローバルRNG不使用。
## - phase: idle -> intro_pending -> choice_pending -> effect_pending -> result_pending -> completed
## - 全ての拒否・エラー時は状態・RNG・counter・historyを一切変更しない。

const U = preload("res://scripts/events/event_util.gd")
const Cond = preload("res://scripts/events/event_conditions.gd")
const MockAdapter = preload("res://scripts/events/event_mock_adapter.gd")

const SUPPORTED_SCHEMA_VERSION := 1
const ALLOWED_CATEGORIES := ["travel", "personal"]
const WEIGHT_MAX := 1000000
const PHASES := ["idle", "intro_pending", "choice_pending", "effect_pending", "result_pending", "completed"]

var _initialized: bool = false
var _catalog: Dictionary = {}
var _rng_travel: RandomNumberGenerator = null
var _rng_personal: RandomNumberGenerator = null

var _counter: int = 0
var _last_day: int = -1
var _consumed_triggers: Dictionary = {} # trigger_id -> true
var _history: Dictionary = {} # event_id -> { scope_id -> day }

var _phase: String = "idle"
var _active_instance_id: String = ""
var _active_trigger_id: String = ""
var _active_category: String = ""
var _active_context: Dictionary = {}
var _active_event_id: String = ""
var _active_choice_id: String = ""
var _active_outcome_id: String = ""
var _eligible_choice_ids: Array = []
var _active_request: Dictionary = {}
var _active_receipt: Dictionary = {}


func setup(catalog: Dictionary, travel_seed: int, personal_seed: int) -> Dictionary:
    if typeof(catalog) != TYPE_DICTIONARY or not catalog.has("events") or not catalog.has("event_ids_sorted") or not catalog.has("dialogs") or not catalog.has("digest"):
        return U.err("invalid_catalog", "catalog dictionary is missing required fields")
    _catalog = U.deep_copy(catalog)
    _rng_travel = RandomNumberGenerator.new()
    _rng_travel.seed = travel_seed
    _rng_personal = RandomNumberGenerator.new()
    _rng_personal.seed = personal_seed

    _counter = 0
    _last_day = -1
    _consumed_triggers = {}
    _history = {}
    _clear_active()
    _phase = "idle"
    _initialized = true
    return U.ok()


func get_phase() -> String:
    return _phase


func begin(trigger_id: String, category: String, context: Dictionary, none_weight: int, force_id = null) -> Dictionary:
    if not _initialized:
        return U.err("not_initialized", "runner is not initialized")
    if _phase != "idle" and _phase != "completed":
        return U.err("invalid_phase", "begin requires idle or completed phase, got '%s'" % _phase)
    if not U.is_nonempty_string(trigger_id):
        return U.err("invalid_trigger_id", "trigger_id must be a non-empty string")
    if _consumed_triggers.has(trigger_id):
        return U.err("duplicate_trigger_id", "trigger_id '%s' was already consumed" % trigger_id)
    if not ALLOWED_CATEGORIES.has(category):
        return U.err("invalid_category", "unsupported category '%s'" % str(category))

    var nw_res := U.to_int_strict(none_weight, 0, WEIGHT_MAX)
    if not nw_res.ok:
        return U.err("invalid_none_weight", "none_weight must be integer in [0, %d]" % WEIGHT_MAX)
    var nw: int = nw_res.value

    var ctx_res := Cond.validate_context(context)
    if not ctx_res.ok:
        return ctx_res
    var ctx: Dictionary = ctx_res.context

    if _last_day >= 0 and ctx["day"] < _last_day:
        return U.err("date_regression", "context day %d is earlier than last executed day %d" % [ctx["day"], _last_day])

    if force_id != null and not U.is_nonempty_string(force_id):
        return U.err("invalid_force_id", "force_id must be null or non-empty string")

    var events: Dictionary = _catalog["events"]
    var event_ids: Array = _catalog["event_ids_sorted"]

    var selected_eid := ""
    var selected_valid_choices: Array = []
    var selected_valid_autos: Array = []

    if force_id != null:
        var fid: String = force_id
        if not events.has(fid):
            return U.err("force_event_not_found", "force_id '%s' not found in catalog" % fid)
        var ev: Dictionary = events[fid]
        var elig := _check_event_eligibility(ev, category, ctx, true)
        if not elig.eligible:
            return U.err("force_event_ineligible", "force_id '%s' is ineligible: %s" % [fid, elig.reason])
        selected_eid = fid
        selected_valid_choices = elig.valid_choices
        selected_valid_autos = elig.valid_autos
    else:
        var candidates: Array = [] # [{id, weight, valid_choices, valid_autos}]
        var total_weight: int = nw
        for eid in event_ids:
            var ev: Dictionary = events[eid]
            var elig := _check_event_eligibility(ev, category, ctx, false)
            if not elig.eligible:
                continue
            var w: int = ev["weight"]
            if w > U.INT32_MAX - total_weight:
                return U.err("weight_overflow", "total candidate weight exceeds INT32_MAX")
            total_weight += w
            candidates.append({
                "id": eid,
                "weight": w,
                "valid_choices": elig.valid_choices,
                "valid_autos": elig.valid_autos,
            })

        # 抽選前に自動報告候補の結果合計ウェイト上限を検証（乱数非消費保証）
        for c in candidates:
            var cev: Dictionary = events[c["id"]]
            if cev["intro_dialog_id"] == null:
                var csum := _sum_outcome_weights(c["valid_autos"])
                if not csum.ok:
                    return csum
                c["auto_total"] = csum.total

        if candidates.is_empty():
            selected_eid = ""
        elif candidates.size() == 1 and nw == 0:
            selected_eid = candidates[0]["id"]
            selected_valid_choices = candidates[0]["valid_choices"]
            selected_valid_autos = candidates[0]["valid_autos"]
        else:
            var rng := _get_rng(category)
            var roll := rng.randi_range(1, total_weight)
            if nw > 0 and roll <= nw:
                selected_eid = ""
            else:
                var acc: int = nw
                for c in candidates:
                    acc += c["weight"]
                    if roll <= acc:
                        selected_eid = c["id"]
                        selected_valid_choices = c["valid_choices"]
                        selected_valid_autos = c["valid_autos"]
                        break

    # introなしの自動報告時は状態更新前にoutcome合計ウェイト上限を検証（force_id経路含む）
    var pre_auto_total: int = 0
    if selected_eid != "" and events[selected_eid]["intro_dialog_id"] == null:
        var sum_r := _sum_outcome_weights(selected_valid_autos)
        if not sum_r.ok:
            return sum_r
        pre_auto_total = sum_r.total

    # ここから状態更新（失敗しない）
    _consumed_triggers[trigger_id] = true
    _last_day = ctx["day"]
    _counter += 1
    var instance_id := "evrun_%06d" % _counter

    _active_instance_id = instance_id
    _active_trigger_id = trigger_id
    _active_category = category
    _active_context = ctx
    _active_choice_id = ""
    _active_outcome_id = ""
    _active_request = {}
    _active_receipt = {}

    if selected_eid == "":
        _active_event_id = ""
        _eligible_choice_ids = []
        _phase = "completed"
        return U.ok({
            "outcome": "none",
            "event_id": "",
            "phase": _phase,
            "instance_id": _active_instance_id,
        })

    var sel_ev: Dictionary = events[selected_eid]
    if not _history.has(selected_eid):
        _history[selected_eid] = {}
    _history[selected_eid][ctx["scope_id"]] = ctx["day"]

    _active_event_id = selected_eid
    _eligible_choice_ids = selected_valid_choices

    if sel_ev["intro_dialog_id"] != null:
        _phase = "intro_pending"
        return U.ok({
            "outcome": "event",
            "event_id": selected_eid,
            "phase": _phase,
            "instance_id": _active_instance_id,
        })

    # introなしの自動報告
    var picked := _pick_outcome_with_total(selected_valid_autos, pre_auto_total, category)
    _active_outcome_id = picked["id"]
    _active_request = _build_request(_active_instance_id, _active_event_id, picked)
    _phase = "effect_pending"
    return U.ok({
        "outcome": "event",
        "event_id": selected_eid,
        "phase": _phase,
        "instance_id": _active_instance_id,
        "outcome_id": _active_outcome_id,
        "request_id": _active_request["request_id"],
    })


func confirm_intro() -> Dictionary:
    if not _initialized:
        return U.err("not_initialized", "runner is not initialized")
    if _phase != "intro_pending":
        return U.err("invalid_phase", "confirm_intro requires intro_pending, got '%s'" % _phase)
    var ev: Dictionary = _catalog["events"][_active_event_id]
    if not ev["choices"].is_empty():
        _phase = "choice_pending"
        return U.ok({"phase": _phase, "instance_id": _active_instance_id})

    var valid_autos := _filter_valid_outcomes(ev["auto_outcomes"], _active_context)
    var sum_r := _sum_outcome_weights(valid_autos)
    if not sum_r.ok:
        return sum_r
    var picked := _pick_outcome_with_total(valid_autos, sum_r.total, _active_category)
    _active_outcome_id = picked["id"]
    _active_request = _build_request(_active_instance_id, _active_event_id, picked)
    _phase = "effect_pending"
    return U.ok({
        "phase": _phase,
        "instance_id": _active_instance_id,
        "outcome_id": _active_outcome_id,
        "request_id": _active_request["request_id"],
    })


func choose(choice_id: String) -> Dictionary:
    if not _initialized:
        return U.err("not_initialized", "runner is not initialized")
    if _phase != "choice_pending":
        return U.err("invalid_phase", "choose requires choice_pending, got '%s'" % _phase)
    if not U.is_nonempty_string(choice_id) or not _eligible_choice_ids.has(choice_id):
        return U.err("invalid_choice", "choice_id '%s' is not available" % str(choice_id))

    var ev: Dictionary = _catalog["events"][_active_event_id]
    var chosen: Dictionary = {}
    for ch in ev["choices"]:
        if ch["id"] == choice_id:
            chosen = ch
            break
    var valid_outcomes := _filter_valid_outcomes(chosen["outcomes"], _active_context)
    var sum_r := _sum_outcome_weights(valid_outcomes)
    if not sum_r.ok:
        return sum_r
    var picked := _pick_outcome_with_total(valid_outcomes, sum_r.total, _active_category)
    _active_choice_id = choice_id
    _active_outcome_id = picked["id"]
    _active_request = _build_request(_active_instance_id, _active_event_id, picked)
    _phase = "effect_pending"
    return U.ok({
        "phase": _phase,
        "instance_id": _active_instance_id,
        "choice_id": _active_choice_id,
        "outcome_id": _active_outcome_id,
        "request_id": _active_request["request_id"],
    })


func get_effect_request() -> Dictionary:
    if not _initialized:
        return U.err("not_initialized", "runner is not initialized")
    if _phase != "effect_pending":
        return U.err("invalid_phase", "get_effect_request requires effect_pending, got '%s'" % _phase)
    return U.ok({"request": U.deep_copy(_active_request)})


func submit_effect_result(receipt) -> Dictionary:
    if not _initialized:
        return U.err("not_initialized", "runner is not initialized")
    if _phase != "effect_pending":
        return U.err("invalid_phase", "submit_effect_result requires effect_pending, got '%s'" % _phase)
    var vr := MockAdapter.validate_receipt(receipt)
    if not vr.ok:
        return vr
    if receipt["request_id"] != _active_request["request_id"]:
        return U.err("receipt_request_mismatch", "receipt request_id '%s' does not match active '%s'" % [receipt["request_id"], _active_request["request_id"]])
    if receipt["status"] == "applied":
        if not U.deep_equal(receipt["applied_effects"], _active_request["effects"]):
            return U.err("receipt_effects_mismatch", "applied_effects must match active request effects in order and content")
    _active_receipt = U.deep_copy(receipt)
    _phase = "result_pending"
    return U.ok({
        "phase": _phase,
        "instance_id": _active_instance_id,
        "status": _active_receipt["status"],
    })


func ack_result() -> Dictionary:
    if not _initialized:
        return U.err("not_initialized", "runner is not initialized")
    if _phase != "result_pending":
        return U.err("invalid_phase", "ack_result requires result_pending, got '%s'" % _phase)
    _phase = "completed"
    return U.ok({"phase": _phase, "instance_id": _active_instance_id})


## UI表示用ビュー（結果未確定・未適用時は結果文や効果値を露出しない）
func get_view() -> Dictionary:
    if not _initialized:
        return U.err("not_initialized", "runner is not initialized")
    if _phase == "idle":
        return U.ok({"view": {"phase": "idle"}})
    if _phase == "completed" and _active_event_id == "":
        return U.ok({"view": {
            "phase": "completed",
            "outcome": "none",
            "instance_id": _active_instance_id,
        }})

    var dialogs: Dictionary = _catalog["dialogs"]
    var ev: Dictionary = _catalog["events"][_active_event_id]
    var intro_lines: Array = []
    if ev["intro_dialog_id"] != null:
        intro_lines = U.deep_copy(dialogs[ev["intro_dialog_id"]])

    match _phase:
        "intro_pending":
            return U.ok({"view": {
                "phase": "intro_pending",
                "instance_id": _active_instance_id,
                "event_id": _active_event_id,
                "category": _active_category,
                "intro_lines": intro_lines,
            }})
        "choice_pending":
            var ch_views: Array = []
            for ch in ev["choices"]:
                if _eligible_choice_ids.has(ch["id"]):
                    var lrows: Array = dialogs[ch["label_dialog_id"]]
                    ch_views.append({
                        "id": ch["id"],
                        "label": lrows[0]["text"],
                        "label_lines": U.deep_copy(lrows),
                    })
            return U.ok({"view": {
                "phase": "choice_pending",
                "instance_id": _active_instance_id,
                "event_id": _active_event_id,
                "category": _active_category,
                "intro_lines": intro_lines,
                "choices": ch_views,
            }})
        "effect_pending":
            return U.ok({"view": {
                "phase": "effect_pending",
                "instance_id": _active_instance_id,
                "event_id": _active_event_id,
                "category": _active_category,
                "choice_id": _active_choice_id,
            }})
        "result_pending", "completed":
            var status: String = _active_receipt["status"]
            var result_lines: Array = []
            var applied_effects: Array = []
            var reason: String = _active_receipt["reason"]
            if status == "applied":
                var oc := _find_outcome(ev, _active_choice_id, _active_outcome_id)
                result_lines = U.deep_copy(dialogs[oc["result_dialog_id"]])
                applied_effects = U.deep_copy(_active_receipt["applied_effects"])
            return U.ok({"view": {
                "phase": _phase,
                "outcome": "event",
                "instance_id": _active_instance_id,
                "event_id": _active_event_id,
                "category": _active_category,
                "choice_id": _active_choice_id,
                "outcome_id": _active_outcome_id,
                "effect_status": status,
                "result_lines": result_lines,
                "applied_effects": applied_effects,
                "reason": reason,
            }})
    return U.err("invalid_phase", "unknown phase '%s'" % _phase)


## 診断・試験用の内部状態スナップショット（深いコピー）
func get_debug_state() -> Dictionary:
    return {
        "initialized": _initialized,
        "phase": _phase,
        "counter": _counter,
        "last_day": _last_day,
        "consumed_triggers": _sorted_triggers(),
        "history": U.deep_copy(_history),
        "rng": {
            "travel": {
                "seed": U.int64_to_string(_rng_travel.seed) if _rng_travel != null else "0",
                "state": U.int64_to_string(_rng_travel.state) if _rng_travel != null else "0",
            },
            "personal": {
                "seed": U.int64_to_string(_rng_personal.seed) if _rng_personal != null else "0",
                "state": U.int64_to_string(_rng_personal.state) if _rng_personal != null else "0",
            },
        },
        "active": {
            "instance_id": _active_instance_id,
            "trigger_id": _active_trigger_id,
            "category": _active_category,
            "context": U.deep_copy(_active_context),
            "event_id": _active_event_id,
            "choice_id": _active_choice_id,
            "outcome_id": _active_outcome_id,
            "eligible_choice_ids": _eligible_choice_ids.duplicate(),
            "request": U.deep_copy(_active_request),
            "receipt": U.deep_copy(_active_receipt),
        },
    }


func export_state() -> Dictionary:
    if not _initialized:
        return U.err("not_initialized", "runner is not initialized")
    return U.ok({
        "state": {
            "schema_version": SUPPORTED_SCHEMA_VERSION,
            "catalog_digest": _catalog["digest"],
            "rng": {
                "travel": {
                    "seed": U.int64_to_string(_rng_travel.seed),
                    "state": U.int64_to_string(_rng_travel.state),
                },
                "personal": {
                    "seed": U.int64_to_string(_rng_personal.seed),
                    "state": U.int64_to_string(_rng_personal.state),
                },
            },
            "counter": _counter,
            "last_day": _last_day,
            "consumed_triggers": _sorted_triggers(),
            "history": U.deep_copy(_history),
            "phase": _phase,
            "active": {
                "instance_id": _active_instance_id,
                "trigger_id": _active_trigger_id,
                "category": _active_category,
                "context": U.deep_copy(_active_context),
                "event_id": _active_event_id,
                "choice_id": _active_choice_id,
                "outcome_id": _active_outcome_id,
                "eligible_choice_ids": _eligible_choice_ids.duplicate(),
                "request": U.deep_copy(_active_request),
                "receipt": U.deep_copy(_active_receipt),
            },
        }
    })


func import_state(data) -> Dictionary:
    if not _initialized:
        return U.err("not_initialized", "runner is not initialized")
    if typeof(data) != TYPE_DICTIONARY:
        return U.err("import_invalid", "state must be a Dictionary")
    var ek := U.check_exact_keys(data, [
        "schema_version", "catalog_digest", "rng", "counter",
        "last_day", "consumed_triggers", "history", "phase", "active"
    ])
    if ek != "":
        return U.err("import_invalid", "state %s" % ek)

    var sv := U.to_int_strict(data["schema_version"], SUPPORTED_SCHEMA_VERSION, SUPPORTED_SCHEMA_VERSION)
    if not sv.ok:
        return U.err("import_unsupported_schema", "unsupported schema_version")
    if typeof(data["catalog_digest"]) != TYPE_STRING or data["catalog_digest"] != _catalog["digest"]:
        return U.err("import_catalog_mismatch", "catalog_digest mismatch")

    # RNG検証
    var rng_raw = data["rng"]
    if typeof(rng_raw) != TYPE_DICTIONARY or U.check_exact_keys(rng_raw, ["travel", "personal"]) != "":
        return U.err("import_rng_invalid", "rng must have exact keys travel, personal")
    var parsed_rng := {}
    for cat in ["travel", "personal"]:
        var sub = rng_raw[cat]
        if typeof(sub) != TYPE_DICTIONARY or U.check_exact_keys(sub, ["seed", "state"]) != "":
            return U.err("import_rng_invalid", "rng.%s must have seed and state" % cat)
        var sr := U.string_to_int64(sub["seed"])
        var st := U.string_to_int64(sub["state"])
        if not sr.ok or not st.ok:
            return U.err("import_rng_invalid", "rng.%s seed/state must be canonical 64-bit decimal strings" % cat)
        var r := RandomNumberGenerator.new()
        r.seed = sr.value
        r.state = st.value
        parsed_rng[cat] = r

    var ctr_r := U.to_int_strict(data["counter"], 0, U.INT32_MAX)
    if not ctr_r.ok:
        return U.err("import_invalid", "counter must be non-negative int")
    var lday_r := U.to_int_strict(data["last_day"], -1, U.INT32_MAX)
    if not lday_r.ok:
        return U.err("import_invalid", "last_day must be int >= -1")
    var new_counter: int = ctr_r.value
    var new_last_day: int = lday_r.value

    if typeof(data["consumed_triggers"]) != TYPE_ARRAY:
        return U.err("import_invalid", "consumed_triggers must be an array")
    var new_triggers := {}
    for t in data["consumed_triggers"]:
        if not U.is_nonempty_string(t):
            return U.err("import_invalid", "consumed_triggers contains invalid entry")
        if new_triggers.has(t):
            return U.err("import_duplicate_trigger", "duplicate consumed_trigger '%s'" % t)
        new_triggers[t] = true

    if typeof(data["history"]) != TYPE_DICTIONARY:
        return U.err("import_invalid", "history must be a Dictionary")
    var events: Dictionary = _catalog["events"]
    var new_history := {}
    for eid in data["history"].keys():
        if typeof(eid) != TYPE_STRING or not events.has(eid):
            return U.err("import_history_invalid", "unknown event_id '%s' in history" % str(eid))
        var scopes = data["history"][eid]
        if typeof(scopes) != TYPE_DICTIONARY:
            return U.err("import_history_invalid", "history[%s] must be Dictionary" % eid)
        new_history[eid] = {}
        for sid in scopes.keys():
            if not U.is_nonempty_string(sid):
                return U.err("import_history_invalid", "history scope_id must be non-empty string")
            var dr := U.to_int_strict(scopes[sid], 0, U.INT32_MAX)
            if not dr.ok:
                return U.err("import_history_invalid", "history day must be non-negative int")
            if new_last_day >= 0 and dr.value > new_last_day:
                return U.err("import_history_invalid", "history day exceeds last_day")
            new_history[eid][sid] = dr.value

    var ph = data["phase"]
    if typeof(ph) != TYPE_STRING or not PHASES.has(ph):
        return U.err("import_invalid_phase", "invalid phase '%s'" % str(ph))

    if ph == "idle":
        if new_counter != 0 or new_last_day != -1 or not new_triggers.is_empty() or not new_history.is_empty():
            return U.err("import_phase_mismatch", "idle phase requires counter=0, last_day=-1, empty triggers and history")
    else:
        if new_counter < 1 or new_last_day < 0 or new_triggers.size() != new_counter:
            return U.err("import_counter_mismatch", "non-idle phase requires counter >= 1, last_day >= 0, and counter == consumed_triggers.size()")

    var act = data["active"]
    if typeof(act) != TYPE_DICTIONARY:
        return U.err("import_invalid", "active must be a Dictionary")
    var aek := U.check_exact_keys(act, [
        "instance_id", "trigger_id", "category", "context",
        "event_id", "choice_id", "outcome_id", "eligible_choice_ids",
        "request", "receipt"
    ])
    if aek != "":
        return U.err("import_invalid", "active %s" % aek)

    for sk in ["instance_id", "trigger_id", "category", "event_id", "choice_id", "outcome_id"]:
        if typeof(act[sk]) != TYPE_STRING:
            return U.err("import_invalid", "active.%s must be a string" % sk)
    for dk in ["context", "request", "receipt"]:
        if typeof(act[dk]) != TYPE_DICTIONARY:
            return U.err("import_invalid", "active.%s must be a Dictionary" % dk)
    if typeof(act["eligible_choice_ids"]) != TYPE_ARRAY:
        return U.err("import_invalid", "active.eligible_choice_ids must be an array")

    var new_act := {}
    if ph == "idle":
        if act["instance_id"] != "" or act["trigger_id"] != "" or act["category"] != "" or act["event_id"] != "" or act["choice_id"] != "" or act["outcome_id"] != "" or not act["context"].is_empty() or not act["eligible_choice_ids"].is_empty() or not act["request"].is_empty() or not act["receipt"].is_empty():
            return U.err("import_phase_mismatch", "idle phase must have all active fields empty")
        new_act = U.deep_copy(act)
    else:
        if act["instance_id"] == "" or act["trigger_id"] == "":
            return U.err("import_phase_mismatch", "active instance_id and trigger_id required")
        if not _is_valid_instance_id_for_counter(act["instance_id"], new_counter):
            return U.err("import_instance_id_mismatch", "active instance_id '%s' is invalid for counter %d" % [act["instance_id"], new_counter])
        if not new_triggers.has(act["trigger_id"]):
            return U.err("import_phase_mismatch", "active trigger_id must be in consumed_triggers")
        if not ALLOWED_CATEGORIES.has(act["category"]):
            return U.err("import_phase_mismatch", "invalid active category")
        var ctx_r := Cond.validate_context(act["context"])
        if not ctx_r.ok:
            return U.err("import_phase_mismatch", "invalid active context: %s" % ctx_r.message)
        var act_ctx: Dictionary = ctx_r.context
        if act_ctx["day"] != new_last_day:
            return U.err("import_history_mismatch", "active context day (%d) must match last_day (%d)" % [act_ctx["day"], new_last_day])

        new_act = U.deep_copy(act)
        new_act["context"] = act_ctx

        if ph == "completed" and act["event_id"] == "":
            if act["choice_id"] != "" or act["outcome_id"] != "" or not act["eligible_choice_ids"].is_empty() or not act["request"].is_empty() or not act["receipt"].is_empty():
                return U.err("import_phase_mismatch", "NONE completed state has unexpected active fields")
        else:
            if act["event_id"] == "" or not events.has(act["event_id"]):
                return U.err("import_phase_mismatch", "unknown active event_id")
            var ev: Dictionary = events[act["event_id"]]
            if ev["category"] != act["category"]:
                return U.err("import_category_mismatch", "active category '%s' does not match event category '%s'" % [act["category"], ev["category"]])
            if not Cond.evaluate(ev["conditions"], act_ctx):
                return U.err("import_condition_mismatch", "active event conditions do not hold for active context")
            if not new_history.has(act["event_id"]) or not new_history[act["event_id"]].has(act_ctx["scope_id"]) or new_history[act["event_id"]][act_ctx["scope_id"]] != act_ctx["day"]:
                return U.err("import_history_mismatch", "history does not match active event_id, scope_id, and day")

            var expected_choices := _compute_valid_choice_ids(ev, act_ctx)
            if not ev["choices"].is_empty():
                if expected_choices.is_empty():
                    return U.err("import_condition_mismatch", "active event has no valid choices for active context")
                if not U.deep_equal(act["eligible_choice_ids"], expected_choices):
                    return U.err("import_choices_mismatch", "eligible_choice_ids does not match valid choices for active context")
            else:
                if not act["eligible_choice_ids"].is_empty():
                    return U.err("import_choices_mismatch", "eligible_choice_ids must be empty for event without choices")
                if _filter_valid_outcomes(ev["auto_outcomes"], act_ctx).is_empty():
                    return U.err("import_condition_mismatch", "active event has no valid auto_outcomes for active context")

            if ph == "intro_pending":
                if ev["intro_dialog_id"] == null:
                    return U.err("import_phase_mismatch", "intro_pending requires event with intro_dialog_id")
                if act["choice_id"] != "" or act["outcome_id"] != "" or not act["request"].is_empty() or not act["receipt"].is_empty():
                    return U.err("import_phase_mismatch", "intro_pending cannot have choice/outcome/request/receipt")
            elif ph == "choice_pending":
                if ev["choices"].is_empty() or act["eligible_choice_ids"].is_empty():
                    return U.err("import_phase_mismatch", "choice_pending requires non-empty choices")
                if act["choice_id"] != "" or act["outcome_id"] != "" or not act["request"].is_empty() or not act["receipt"].is_empty():
                    return U.err("import_phase_mismatch", "choice_pending cannot have choice_id/outcome/request/receipt")
            elif ph in ["effect_pending", "result_pending", "completed"]:
                if not ev["choices"].is_empty():
                    if act["choice_id"] == "" or not expected_choices.has(act["choice_id"]):
                        return U.err("import_phase_mismatch", "active choice_id '%s' is not valid for context" % act["choice_id"])
                else:
                    if act["choice_id"] != "":
                        return U.err("import_phase_mismatch", "choice_id must be empty for auto_outcomes event")
                if act["outcome_id"] == "":
                    return U.err("import_phase_mismatch", "%s requires outcome_id" % ph)
                var oc := _find_outcome(ev, act["choice_id"], act["outcome_id"])
                if oc.is_empty():
                    return U.err("import_phase_mismatch", "invalid choice_id/outcome_id combination")
                if not Cond.evaluate(oc["conditions"], act_ctx):
                    return U.err("import_condition_mismatch", "selected outcome conditions do not hold for active context")
                var req_v := MockAdapter._validate_request(act["request"])
                if not req_v.ok:
                    return U.err("import_phase_mismatch", "invalid active request: %s" % req_v.message)
                var req: Dictionary = act["request"]
                if req["request_id"] != "evreq_%s" % act["instance_id"]:
                    return U.err("import_request_id_mismatch", "active request_id does not match instance_id")
                if req["instance_id"] != act["instance_id"] or req["event_id"] != act["event_id"] or req["outcome_id"] != act["outcome_id"]:
                    return U.err("import_phase_mismatch", "active request does not match active event/outcome")
                if not U.deep_equal(req["effects"], oc["effects"]):
                    return U.err("import_request_effects_mismatch", "active request effects do not match outcome definition")
                if ph == "effect_pending":
                    if not act["receipt"].is_empty():
                        return U.err("import_phase_mismatch", "effect_pending must have empty receipt")
                else:
                    var rec_v := MockAdapter.validate_receipt(act["receipt"])
                    if not rec_v.ok or act["receipt"]["request_id"] != req["request_id"]:
                        return U.err("import_phase_mismatch", "invalid or mismatched active receipt")
                    if act["receipt"]["status"] == "applied" and not U.deep_equal(act["receipt"]["applied_effects"], req["effects"]):
                        return U.err("import_phase_mismatch", "applied receipt effects mismatch")

    # 全検証成功 -> 一括適用
    _rng_travel = parsed_rng["travel"]
    _rng_personal = parsed_rng["personal"]
    _counter = new_counter
    _last_day = new_last_day
    _consumed_triggers = new_triggers
    _history = new_history
    _phase = ph
    _active_instance_id = new_act["instance_id"]
    _active_trigger_id = new_act["trigger_id"]
    _active_category = new_act["category"]
    _active_context = new_act["context"]
    _active_event_id = new_act["event_id"]
    _active_choice_id = new_act["choice_id"]
    _active_outcome_id = new_act["outcome_id"]
    _eligible_choice_ids = new_act["eligible_choice_ids"]
    _active_request = new_act["request"]
    _active_receipt = new_act["receipt"]
    return U.ok()


func _check_event_eligibility(ev: Dictionary, category: String, ctx: Dictionary, is_forced: bool) -> Dictionary:
    if ev["category"] != category:
        return {"eligible": false, "reason": "category_mismatch"}
    if not is_forced and ev["weight"] <= 0:
        return {"eligible": false, "reason": "zero_weight"}
    if not Cond.evaluate(ev["conditions"], ctx):
        return {"eligible": false, "reason": "condition_false"}
    var cd: int = ev["cooldown_days"]
    if cd > 0 and _history.has(ev["id"]) and _history[ev["id"]].has(ctx["scope_id"]):
        var prev_day: int = _history[ev["id"]][ctx["scope_id"]]
        if ctx["day"] < prev_day + cd:
            return {"eligible": false, "reason": "cooldown_active"}

    var valid_choices: Array = []
    var valid_autos: Array = []
    if not ev["choices"].is_empty():
        valid_choices = _compute_valid_choice_ids(ev, ctx)
        if valid_choices.is_empty():
            return {"eligible": false, "reason": "no_valid_choices"}
    else:
        valid_autos = _filter_valid_outcomes(ev["auto_outcomes"], ctx)
        if valid_autos.is_empty():
            return {"eligible": false, "reason": "no_valid_auto_outcomes"}

    return {
        "eligible": true,
        "reason": "",
        "valid_choices": valid_choices,
        "valid_autos": valid_autos,
    }


func _compute_valid_choice_ids(ev: Dictionary, ctx: Dictionary) -> Array:
    var out: Array = []
    for ch in ev["choices"]:
        if Cond.evaluate(ch["conditions"], ctx):
            var vos := _filter_valid_outcomes(ch["outcomes"], ctx)
            if not vos.is_empty():
                out.append(ch["id"])
    return out


func _filter_valid_outcomes(outcomes: Array, ctx: Dictionary) -> Array:
    var out: Array = []
    for oc in outcomes:
        if Cond.evaluate(oc["conditions"], ctx):
            out.append(oc)
    out.sort_custom(func(a, b): return a["id"] < b["id"])
    return out


func _sum_outcome_weights(sorted_outcomes: Array) -> Dictionary:
    if sorted_outcomes.is_empty():
        return U.err("no_valid_outcomes", "no valid outcomes available")
    var total: int = 0
    for oc in sorted_outcomes:
        var w: int = oc["weight"]
        if w > U.INT32_MAX - total:
            return U.err("weight_overflow", "total outcome weight exceeds INT32_MAX")
        total += w
    return U.ok({"total": total})


func _pick_outcome_with_total(sorted_outcomes: Array, total: int, category: String) -> Dictionary:
    if sorted_outcomes.size() == 1:
        return sorted_outcomes[0]
    var rng := _get_rng(category)
    var roll := rng.randi_range(1, total)
    var acc: int = 0
    for oc in sorted_outcomes:
        acc += oc["weight"]
        if roll <= acc:
            return oc
    return sorted_outcomes[sorted_outcomes.size() - 1]


static func _is_valid_instance_id_for_counter(instance_id: String, counter: int) -> bool:
    if counter < 1:
        return false
    return instance_id == ("evrun_%06d" % counter)


func _build_request(instance_id: String, event_id: String, outcome: Dictionary) -> Dictionary:
    return {
        "schema_version": SUPPORTED_SCHEMA_VERSION,
        "request_id": "evreq_%s" % instance_id,
        "instance_id": instance_id,
        "event_id": event_id,
        "outcome_id": outcome["id"],
        "effects": U.deep_copy(outcome["effects"]),
    }


func _get_rng(category: String) -> RandomNumberGenerator:
    return _rng_travel if category == "travel" else _rng_personal


func _sorted_triggers() -> Array:
    var arr := _consumed_triggers.keys()
    arr.sort()
    return arr


func _clear_active() -> void:
    _active_instance_id = ""
    _active_trigger_id = ""
    _active_category = ""
    _active_context = {}
    _active_event_id = ""
    _active_choice_id = ""
    _active_outcome_id = ""
    _eligible_choice_ids = []
    _active_request = {}
    _active_receipt = {}


static func _has_choice(ev: Dictionary, cid) -> bool:
    if typeof(cid) != TYPE_STRING:
        return false
    for ch in ev["choices"]:
        if ch["id"] == cid:
            return true
    return false


static func _find_outcome(ev: Dictionary, choice_id: String, outcome_id: String) -> Dictionary:
    if choice_id == "":
        for oc in ev["auto_outcomes"]:
            if oc["id"] == outcome_id:
                return oc
        return {}
    for ch in ev["choices"]:
        if ch["id"] == choice_id:
            for oc in ch["outcomes"]:
                if oc["id"] == outcome_id:
                    return oc
            return {}
    return {}
