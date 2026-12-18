extends RefCounted
## EV-1a カタログローダー（JSON制御定義 + CSV台本の分離読込・全参照整合性検証）
##
## - JSONのオブジェクトキー重複はGodot標準JSONパーサーの仕様上後勝ち上書きとなる（既知制約）。
## - 配列内のID重複・未知キー・型不正・範囲外・参照切れ・CSV規約違反はすべてエラーとして拒否する。
## - 不正時は部分読込を行わず、呼び出し元の既存カタログに影響を与えない。

const U = preload("res://scripts/events/event_util.gd")
const CsvParser = preload("res://scripts/events/event_csv_parser.gd")
const Cond = preload("res://scripts/events/event_conditions.gd")
const DialogStage = preload("res://scripts/events/event_dialog_stage.gd")

const SUPPORTED_SCHEMA_VERSION := 1
const ALLOWED_CATEGORIES := ["travel", "personal"]
const WEIGHT_MAX := 1000000
const COOLDOWN_MAX := 3650
const EFFECT_ABS_MAX := 1000000
const CSV_HEADER_LEGACY := ["id", "seq", "speaker", "text", "portrait"]
const CSV_HEADER := CSV_HEADER_LEGACY
const CSV_HEADER_STAGE := [
    "id", "seq", "speaker", "text", "portrait",
    "portrait_left", "portrait_right", "active_side", "background"
]


static func load_from_json_file(json_path: String) -> Dictionary:
    if not _is_safe_event_res_path(json_path, ".json"):
        return U.err("invalid_catalog_path", "catalog path must be under res://data/events/ without '..': %s" % json_path)
    if not FileAccess.file_exists(json_path):
        return U.err("catalog_not_found", "catalog file not found: %s" % json_path)
    var f := FileAccess.open(json_path, FileAccess.READ)
    if f == null:
        return U.err("catalog_open_failed", "failed to open catalog file: %s" % json_path)
    var raw_text := f.get_as_text()
    f.close()
    if raw_text.begins_with("\ufeff"):
        raw_text = raw_text.substr(1)
    var jp := JSON.new()
    var perr := jp.parse(raw_text)
    if perr != OK:
        return U.err("json_parse_error", "%s:%d: %s" % [json_path, jp.get_error_line(), jp.get_error_message()])
    var csv_texts := {}
    var data = jp.data
    if typeof(data) == TYPE_DICTIONARY and data.has("dialog_files") and typeof(data["dialog_files"]) == TYPE_ARRAY:
        for p in data["dialog_files"]:
            if typeof(p) == TYPE_STRING and _is_safe_event_res_path(p, ".csv") and FileAccess.file_exists(p):
                if not csv_texts.has(p):
                    var cf := FileAccess.open(p, FileAccess.READ)
                    if cf == null:
                        return U.err("csv_open_failed", "failed to open csv file: %s" % p)
                    csv_texts[p] = cf.get_as_text()
                    cf.close()
    return load_from_raw(data, csv_texts, json_path)


static func load_from_raw(data, csv_texts: Dictionary, source_label: String = "memory") -> Dictionary:
    if typeof(data) != TYPE_DICTIONARY:
        return U.err("json_root_invalid", "%s: root must be a JSON object" % source_label)
    var ek := U.check_exact_keys(data, ["schema_version", "dialog_files", "events"])
    if ek != "":
        return U.err("json_root_invalid", "%s: %s" % [source_label, ek])
    var sv := U.to_int_strict(data["schema_version"], SUPPORTED_SCHEMA_VERSION, SUPPORTED_SCHEMA_VERSION)
    if not sv.ok:
        return U.err("unsupported_schema_version", "%s: unsupported schema_version" % source_label)

    var dfiles = data["dialog_files"]
    if typeof(dfiles) != TYPE_ARRAY or dfiles.is_empty():
        return U.err("dialog_files_invalid", "%s: dialog_files must be a non-empty array" % source_label)
    var seen_files := {}
    for idx in dfiles.size():
        var p = dfiles[idx]
        if typeof(p) != TYPE_STRING or not _is_safe_event_res_path(p, ".csv"):
            return U.err("dialog_files_invalid", "%s: invalid dialog_files[%d]: %s" % [source_label, idx, str(p)])
        if seen_files.has(p):
            return U.err("dialog_files_duplicate", "%s: duplicate dialog_files entry: %s" % [source_label, p])
        seen_files[p] = true
        if not csv_texts.has(p):
            return U.err("csv_not_found", "%s: dialog file not found: %s" % [source_label, p])

    # CSV全ファイル読込・検証
    var dialogs := {} # id -> Array of {seq, speaker, text, portrait (, stage)}
    var raw_stage_by_id := {} # id -> Array of raw stage records (9列形式のみ)
    var id_owner_file := {}
    for p in dfiles:
        var parsed := CsvParser.parse_text(csv_texts[p], p)
        if not parsed.ok:
            return parsed
        var records: Array = parsed.records
        if records.is_empty():
            return U.err("csv_empty", "%s: missing CSV header" % p)
        var header_cells: Array = records[0].cells
        var is_stage_csv := false
        if header_cells == CSV_HEADER_LEGACY:
            is_stage_csv = false
        elif header_cells == CSV_HEADER_STAGE:
            is_stage_csv = true
        else:
            return U.err("csv_bad_header", "%s: header must be %s or %s, got %s" % [p, str(CSV_HEADER_LEGACY), str(CSV_HEADER_STAGE), str(header_cells)])
        var expected_cols := 9 if is_stage_csv else 5
        var seen_seq_in_file := {}
        for r_idx in range(1, records.size()):
            var rec: Dictionary = records[r_idx]
            var line_no: int = rec.line
            var cells: Array = rec.cells
            if cells.size() != expected_cols:
                return U.err("csv_bad_column_count", "%s:%d: expected %d columns, got %d" % [p, line_no, expected_cols, cells.size()])
            var did: String = cells[0]
            var seq_str: String = cells[1]
            var speaker: String = cells[2]
            var text: String = cells[3]
            var portrait: String = cells[4]

            if not did.begins_with("evt_") or did.length() <= 4:
                return U.err("csv_bad_dialog_id", "%s:%d: id must start with 'evt_': '%s'" % [p, line_no, did])
            if id_owner_file.has(did) and id_owner_file[did] != p:
                return U.err("csv_cross_file_duplicate_id", "%s:%d: dialog id '%s' already defined in %s" % [p, line_no, did, id_owner_file[did]])
            id_owner_file[did] = p

            var seq_res := _parse_nonneg_int_strict(seq_str)
            if not seq_res.ok:
                return U.err("csv_bad_seq", "%s:%d: invalid seq '%s'" % [p, line_no, seq_str])
            var seq: int = seq_res.value
            var seq_key := "%s#%d" % [did, seq]
            if seen_seq_in_file.has(seq_key):
                return U.err("csv_duplicate_seq", "%s:%d: duplicate id+seq (%s, %d)" % [p, line_no, did, seq])
            seen_seq_in_file[seq_key] = true

            if speaker.strip_edges().to_upper() == "DEV":
                return U.err("csv_dev_forbidden", "%s:%d: speaker=DEV is forbidden" % [p, line_no])
            if text == "":
                return U.err("csv_empty_text", "%s:%d: text must not be empty" % [p, line_no])
            if is_stage_csv:
                var st_parse := DialogStage.parse_stage_raw_row(cells, seq, p, line_no)
                if not st_parse.ok:
                    return st_parse
                if not raw_stage_by_id.has(did):
                    raw_stage_by_id[did] = []
                raw_stage_by_id[did].append(st_parse.raw_row)
            else:
                if portrait != "" and not portrait.begins_with("res://"):
                    return U.err("csv_bad_portrait", "%s:%d: portrait must be empty or res:// path" % [p, line_no])

            if not dialogs.has(did):
                dialogs[did] = []
            dialogs[did].append({
                "seq": seq,
                "speaker": speaker,
                "text": text,
                "portrait": portrait,
            })

    # seq整数昇順ソートおよび9列CSVの独立ステージ状態解決
    for did in dialogs.keys():
        var arr: Array = dialogs[did]
        arr.sort_custom(func(a, b): return a["seq"] < b["seq"])
        if raw_stage_by_id.has(did):
            var raw_arr: Array = raw_stage_by_id[did]
            raw_arr.sort_custom(func(a, b): return a["seq"] < b["seq"])
            var res_stage := DialogStage.resolve_dialog_stage_sequence(did, raw_arr)
            if not res_stage.ok:
                return res_stage
            var stages: Array = res_stage.stages
            for i in arr.size():
                arr[i]["stage"] = stages[i]

    # events 配列検証
    var raw_events = data["events"]
    if typeof(raw_events) != TYPE_ARRAY:
        return U.err("events_invalid", "%s: events must be an array" % source_label)
    var events := {}
    var event_ids_sorted: Array[String] = []
    var referenced_dialogs := {}

    for e_idx in raw_events.size():
        var ev_raw = raw_events[e_idx]
        var ev_res := _validate_event(ev_raw, e_idx, dialogs, referenced_dialogs, raw_stage_by_id)
        if not ev_res.ok:
            return ev_res
        var ev: Dictionary = ev_res.event
        var eid: String = ev["id"]
        if events.has(eid):
            return U.err("duplicate_event_id", "duplicate event id '%s'" % eid)
        events[eid] = ev
        event_ids_sorted.append(eid)

    event_ids_sorted.sort()

    var warnings: Array[String] = []
    var dialog_keys := dialogs.keys()
    dialog_keys.sort()
    for did in dialog_keys:
        if not referenced_dialogs.has(did):
            warnings.append("unreferenced dialog_id '%s' in %s" % [did, id_owner_file[did]])

    var digest := _compute_digest(dfiles, csv_texts, events, event_ids_sorted)

    return U.ok({
        "catalog": {
            "schema_version": SUPPORTED_SCHEMA_VERSION,
            "source": source_label,
            "dialog_files": dfiles.duplicate(),
            "events": events,
            "event_ids_sorted": event_ids_sorted,
            "dialogs": dialogs,
            "digest": digest,
        },
        "warnings": warnings,
    })


static func _validate_event(raw, idx: int, dialogs: Dictionary, referenced_dialogs: Dictionary, raw_stage_by_id: Dictionary = {}) -> Dictionary:
    var p := "events[%d]" % idx
    if typeof(raw) != TYPE_DICTIONARY:
        return U.err("event_invalid", "%s: must be an object" % p)
    var ek := U.check_exact_keys(raw, [
        "id", "category", "layer", "tier", "weight", "conditions",
        "cooldown_days", "intro_dialog_id", "choices", "auto_outcomes"
    ])
    if ek != "":
        return U.err("event_invalid", "%s: %s" % [p, ek])
    if not U.is_nonempty_string(raw["id"]):
        return U.err("event_invalid", "%s: id must be a non-empty string" % p)
    var eid: String = raw["id"]
    p = "event[%s]" % eid

    var cat = raw["category"]
    if typeof(cat) != TYPE_STRING or not ALLOWED_CATEGORIES.has(cat):
        return U.err("unsupported_category", "%s: unsupported category '%s'" % [p, str(cat)])
    if not U.is_nonempty_string(raw["layer"]):
        return U.err("event_invalid", "%s: layer must be a non-empty string" % p)
    if not U.is_nonempty_string(raw["tier"]):
        return U.err("event_invalid", "%s: tier must be a non-empty string" % p)

    var wr := U.to_int_strict(raw["weight"], 0, WEIGHT_MAX)
    if not wr.ok:
        return U.err("event_invalid", "%s: weight must be integer in [0, %d]" % [p, WEIGHT_MAX])
    var cr := Cond.validate_condition(raw["conditions"], "%s.conditions" % p)
    if not cr.ok:
        return cr
    var cdr := U.to_int_strict(raw["cooldown_days"], 0, COOLDOWN_MAX)
    if not cdr.ok:
        return U.err("event_invalid", "%s: cooldown_days must be integer in [0, %d]" % [p, COOLDOWN_MAX])

    var intro_id = raw["intro_dialog_id"]
    if intro_id != null:
        if not U.is_nonempty_string(intro_id):
            return U.err("event_invalid", "%s: intro_dialog_id must be null or non-empty string" % p)
        if not dialogs.has(intro_id):
            return U.err("missing_dialog_ref", "%s: intro_dialog_id '%s' not found in CSV" % [p, intro_id])
        referenced_dialogs[intro_id] = true

    if typeof(raw["choices"]) != TYPE_ARRAY or typeof(raw["auto_outcomes"]) != TYPE_ARRAY:
        return U.err("event_invalid", "%s: choices and auto_outcomes must be arrays" % p)
    var raw_choices: Array = raw["choices"]
    var raw_autos: Array = raw["auto_outcomes"]

    if raw_choices.is_empty() and raw_autos.is_empty():
        return U.err("event_invalid", "%s: choices and auto_outcomes cannot both be empty" % p)
    if not raw_choices.is_empty():
        if intro_id == null:
            return U.err("event_invalid", "%s: intro_dialog_id is required when choices is non-empty" % p)
        if not raw_autos.is_empty():
            return U.err("event_invalid", "%s: auto_outcomes must be empty when choices is non-empty" % p)

    var choices: Array = []
    var seen_choices := {}
    for c_idx in raw_choices.size():
        var cres := _validate_choice(raw_choices[c_idx], "%s.choices[%d]" % [p, c_idx], dialogs, referenced_dialogs, raw_stage_by_id)
        if not cres.ok:
            return cres
        var ch: Dictionary = cres.choice
        if seen_choices.has(ch["id"]):
            return U.err("duplicate_choice_id", "%s: duplicate choice id '%s'" % [p, ch["id"]])
        seen_choices[ch["id"]] = true
        choices.append(ch)

    var autos: Array = []
    var seen_autos := {}
    for a_idx in raw_autos.size():
        var ares := _validate_outcome(raw_autos[a_idx], "%s.auto_outcomes[%d]" % [p, a_idx], dialogs, referenced_dialogs)
        if not ares.ok:
            return ares
        var oc: Dictionary = ares.outcome
        if seen_autos.has(oc["id"]):
            return U.err("duplicate_outcome_id", "%s: duplicate auto_outcome id '%s'" % [p, oc["id"]])
        seen_autos[oc["id"]] = true
        autos.append(oc)

    return U.ok({
        "event": {
            "id": eid,
            "category": cat,
            "layer": raw["layer"],
            "tier": raw["tier"],
            "weight": wr.value,
            "conditions": U.deep_copy(raw["conditions"]),
            "cooldown_days": cdr.value,
            "intro_dialog_id": intro_id,
            "choices": choices,
            "auto_outcomes": autos,
        }
    })


static func _validate_choice(raw, path: String, dialogs: Dictionary, referenced_dialogs: Dictionary, raw_stage_by_id: Dictionary = {}) -> Dictionary:
    if typeof(raw) != TYPE_DICTIONARY:
        return U.err("choice_invalid", "%s: must be an object" % path)
    var ek := U.check_exact_keys(raw, ["id", "label_dialog_id", "conditions", "outcomes"])
    if ek != "":
        return U.err("choice_invalid", "%s: %s" % [path, ek])
    if not U.is_nonempty_string(raw["id"]):
        return U.err("choice_invalid", "%s: id must be a non-empty string" % path)
    var cid: String = raw["id"]
    var ldid = raw["label_dialog_id"]
    if not U.is_nonempty_string(ldid):
        return U.err("choice_invalid", "%s: label_dialog_id must be a non-empty string" % path)
    if not dialogs.has(ldid):
        return U.err("missing_dialog_ref", "%s: label_dialog_id '%s' not found in CSV" % [path, ldid])
    var lrows: Array = dialogs[ldid]
    if lrows.size() != 1:
        return U.err("label_not_single_line", "%s: label_dialog_id '%s' must have exactly 1 row, got %d" % [path, ldid, lrows.size()])
    if lrows[0]["speaker"] != "" or lrows[0]["portrait"] != "":
        return U.err("label_has_speaker_or_portrait", "%s: label_dialog_id '%s' must have empty speaker and portrait" % [path, ldid])
    if raw_stage_by_id.has(ldid):
        var l_raw: Array = raw_stage_by_id[ldid]
        var l_st_res := DialogStage.validate_label_stage_fields_empty(l_raw[0], path, ldid)
        if not l_st_res.ok:
            return l_st_res
    referenced_dialogs[ldid] = true

    var cr := Cond.validate_condition(raw["conditions"], "%s.conditions" % path)
    if not cr.ok:
        return cr
    if typeof(raw["outcomes"]) != TYPE_ARRAY or raw["outcomes"].is_empty():
        return U.err("choice_invalid", "%s: outcomes must be a non-empty array" % path)

    var outcomes: Array = []
    var seen_outcomes := {}
    for o_idx in raw["outcomes"].size():
        var ores := _validate_outcome(raw["outcomes"][o_idx], "%s.outcomes[%d]" % [path, o_idx], dialogs, referenced_dialogs)
        if not ores.ok:
            return ores
        var oc: Dictionary = ores.outcome
        if seen_outcomes.has(oc["id"]):
            return U.err("duplicate_outcome_id", "%s: duplicate outcome id '%s'" % [path, oc["id"]])
        seen_outcomes[oc["id"]] = true
        outcomes.append(oc)

    return U.ok({
        "choice": {
            "id": cid,
            "label_dialog_id": ldid,
            "conditions": U.deep_copy(raw["conditions"]),
            "outcomes": outcomes,
        }
    })


static func _validate_outcome(raw, path: String, dialogs: Dictionary, referenced_dialogs: Dictionary) -> Dictionary:
    if typeof(raw) != TYPE_DICTIONARY:
        return U.err("outcome_invalid", "%s: must be an object" % path)
    var ek := U.check_exact_keys(raw, ["id", "weight", "conditions", "result_dialog_id", "effects"])
    if ek != "":
        return U.err("outcome_invalid", "%s: %s" % [path, ek])
    if not U.is_nonempty_string(raw["id"]):
        return U.err("outcome_invalid", "%s: id must be a non-empty string" % path)
    var wr := U.to_int_strict(raw["weight"], 1, WEIGHT_MAX)
    if not wr.ok:
        return U.err("outcome_invalid", "%s: weight must be integer in [1, %d]" % [path, WEIGHT_MAX])
    var cr := Cond.validate_condition(raw["conditions"], "%s.conditions" % path)
    if not cr.ok:
        return cr
    var rdid = raw["result_dialog_id"]
    if not U.is_nonempty_string(rdid):
        return U.err("outcome_invalid", "%s: result_dialog_id must be a non-empty string" % path)
    if not dialogs.has(rdid):
        return U.err("missing_dialog_ref", "%s: result_dialog_id '%s' not found in CSV" % [path, rdid])
    referenced_dialogs[rdid] = true

    if typeof(raw["effects"]) != TYPE_ARRAY:
        return U.err("outcome_invalid", "%s: effects must be an array" % path)
    var effects: Array = []
    for f_idx in raw["effects"].size():
        var fres := validate_effect(raw["effects"][f_idx], "%s.effects[%d]" % [path, f_idx])
        if not fres.ok:
            return fres
        effects.append(fres.effect)

    return U.ok({
        "outcome": {
            "id": raw["id"],
            "weight": wr.value,
            "conditions": U.deep_copy(raw["conditions"]),
            "result_dialog_id": rdid,
            "effects": effects,
        }
    })


static func validate_effect(raw, path: String) -> Dictionary:
    if typeof(raw) != TYPE_DICTIONARY:
        return U.err("effect_invalid", "%s: effect must be an object" % path)
    if not raw.has("type") or typeof(raw["type"]) != TYPE_STRING:
        return U.err("effect_invalid", "%s: missing string 'type'" % path)
    var t: String = raw["type"]
    match t:
        "money_delta", "convoy_condition_delta", "reputation_delta":
            var ek := U.check_exact_keys(raw, ["type", "value"])
            if ek != "":
                return U.err("effect_invalid", "%s: %s" % [path, ek])
            var nr := U.to_number_strict(raw["value"], float(EFFECT_ABS_MAX))
            if not nr.ok:
                return U.err("effect_invalid", "%s: value must be finite number within [-%d, %d]" % [path, EFFECT_ABS_MAX, EFFECT_ABS_MAX])
            return U.ok({"effect": {"type": t, "value": nr.value}})
        "travel_days_delta":
            var ek := U.check_exact_keys(raw, ["type", "value"])
            if ek != "":
                return U.err("effect_invalid", "%s: %s" % [path, ek])
            var ir := U.to_int_strict(raw["value"], -EFFECT_ABS_MAX, EFFECT_ABS_MAX)
            if not ir.ok:
                return U.err("effect_invalid", "%s: value must be integer within [-%d, %d]" % [path, EFFECT_ABS_MAX, EFFECT_ABS_MAX])
            return U.ok({"effect": {"type": t, "value": ir.value}})
        "cargo_delta":
            var ek := U.check_exact_keys(raw, ["type", "product_id", "quantity"])
            if ek != "":
                return U.err("effect_invalid", "%s: %s" % [path, ek])
            if not U.is_nonempty_string(raw["product_id"]):
                return U.err("effect_invalid", "%s: product_id must be non-empty string" % path)
            var qr := U.to_int_strict(raw["quantity"], -EFFECT_ABS_MAX, EFFECT_ABS_MAX)
            if not qr.ok:
                return U.err("effect_invalid", "%s: quantity must be integer within [-%d, %d]" % [path, EFFECT_ABS_MAX, EFFECT_ABS_MAX])
            return U.ok({"effect": {"type": t, "product_id": raw["product_id"], "quantity": qr.value}})
        "information_gain":
            var ek := U.check_exact_keys(raw, ["type", "information_id"])
            if ek != "":
                return U.err("effect_invalid", "%s: %s" % [path, ek])
            if not U.is_nonempty_string(raw["information_id"]):
                return U.err("effect_invalid", "%s: information_id must be non-empty string" % path)
            return U.ok({"effect": {"type": t, "information_id": raw["information_id"]}})
        "flag_set":
            var ek := U.check_exact_keys(raw, ["type", "flag_id", "value"])
            if ek != "":
                return U.err("effect_invalid", "%s: %s" % [path, ek])
            if not U.is_nonempty_string(raw["flag_id"]):
                return U.err("effect_invalid", "%s: flag_id must be non-empty string" % path)
            if typeof(raw["value"]) != TYPE_BOOL:
                return U.err("effect_invalid", "%s: value must be bool" % path)
            return U.ok({"effect": {"type": t, "flag_id": raw["flag_id"], "value": raw["value"]}})
        _:
            return U.err("effect_unknown_type", "%s: unsupported effect type '%s'" % [path, t])


static func _is_safe_event_res_path(p: String, suffix: String) -> bool:
    if not p.begins_with("res://data/events/"):
        return false
    if not p.ends_with(suffix):
        return false
    if p.find("..") >= 0 or p.find("\\") >= 0:
        return false
    return true


static func _parse_nonneg_int_strict(s: String) -> Dictionary:
    if s == "" or s.length() > 10:
        return {"ok": false, "value": 0}
    var re := RegEx.new()
    re.compile("^(0|[1-9][0-9]*)$")
    if re.search(s) == null:
        return {"ok": false, "value": 0}
    var iv := s.to_int()
    if str(iv) != s or iv > U.INT32_MAX:
        return {"ok": false, "value": 0}
    return {"ok": true, "value": iv}


static func _compute_digest(dfiles: Array, csv_texts: Dictionary, events: Dictionary, event_ids_sorted: Array[String]) -> String:
    var ctx := HashingContext.new()
    ctx.start(HashingContext.HASH_SHA256)
    var sorted_files := dfiles.duplicate()
    sorted_files.sort()
    for p in sorted_files:
        ctx.update(("F:" + String(p) + "\n").to_utf8_buffer())
        ctx.update(String(csv_texts[p]).to_utf8_buffer())
    for eid in event_ids_sorted:
        ctx.update(("E:" + eid + ":" + JSON.stringify(events[eid])).to_utf8_buffer())
    return ctx.finish().hex_encode()
