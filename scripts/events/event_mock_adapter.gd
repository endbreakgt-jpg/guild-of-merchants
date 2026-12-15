extends RefCounted
## EV-1a 試験用模擬効果適用アダプタ（本体経済非依存）
##
## - EffectRequestを一括で受理(applied)または拒否(rejected)する。
## - request_id単位の冪等性台帳を保持し、同ID同内容の再送には同一receiptを返す（applied_count不変）。
## - 同ID異内容はエラーとして拒否し、台帳・applied_countを変更しない。
## - 空効果の受理も論理適用回数+1。拒否時は一部適用せずapplied_count不変。

const U = preload("res://scripts/events/event_util.gd")
const Catalog = preload("res://scripts/events/event_catalog.gd")

const SUPPORTED_SCHEMA_VERSION := 1

var _reject_all: bool = false
var _reject_reason: String = "mock_rejected"
var _applied_count: int = 0
var _records: Dictionary = {} # request_id -> {"request": Dict, "receipt": Dict}


func set_reject_mode(enabled: bool, reason: String = "mock_rejected") -> Dictionary:
    if enabled and reason == "":
        return U.err("invalid_reject_reason", "reject reason must be non-empty when reject mode is enabled")
    _reject_all = enabled
    if reason != "":
        _reject_reason = reason
    return U.ok()


func is_reject_mode() -> bool:
    return _reject_all


func get_applied_count() -> int:
    return _applied_count


func has_receipt(request_id: String) -> bool:
    return _records.has(request_id)


func get_receipt(request_id: String) -> Variant:
    if not _records.has(request_id):
        return null
    return U.deep_copy(_records[request_id]["receipt"])


func apply_request(req) -> Dictionary:
    var vr := _validate_request(req)
    if not vr.ok:
        return vr
    var rid: String = req["request_id"]
    if _records.has(rid):
        if U.deep_equal(_records[rid]["request"], req):
            return U.ok({
                "receipt": U.deep_copy(_records[rid]["receipt"]),
                "idempotent": true,
            })
        return U.err("mock_request_id_conflict", "request_id '%s' already recorded with different content" % rid)

    var receipt: Dictionary
    if _reject_all:
        receipt = {
            "request_id": rid,
            "status": "rejected",
            "applied_effects": [],
            "reason": _reject_reason,
        }
    else:
        receipt = {
            "request_id": rid,
            "status": "applied",
            "applied_effects": U.deep_copy(req["effects"]),
            "reason": "",
        }
        _applied_count += 1

    _records[rid] = {
        "request": U.deep_copy(req),
        "receipt": U.deep_copy(receipt),
    }
    return U.ok({
        "receipt": U.deep_copy(receipt),
        "idempotent": false,
    })


func export_state() -> Dictionary:
    return {
        "schema_version": SUPPORTED_SCHEMA_VERSION,
        "reject_all": _reject_all,
        "reject_reason": _reject_reason,
        "applied_count": _applied_count,
        "records": U.deep_copy(_records),
    }


func import_state(data) -> Dictionary:
    if typeof(data) != TYPE_DICTIONARY:
        return U.err("mock_import_invalid", "mock state must be a Dictionary")
    var ek := U.check_exact_keys(data, ["schema_version", "reject_all", "reject_reason", "applied_count", "records"])
    if ek != "":
        return U.err("mock_import_invalid", "mock state %s" % ek)
    var sv := U.to_int_strict(data["schema_version"], SUPPORTED_SCHEMA_VERSION, SUPPORTED_SCHEMA_VERSION)
    if not sv.ok:
        return U.err("mock_import_schema", "unsupported mock schema_version")
    if typeof(data["reject_all"]) != TYPE_BOOL:
        return U.err("mock_import_invalid", "reject_all must be bool")
    if not U.is_nonempty_string(data["reject_reason"]):
        return U.err("mock_import_invalid", "reject_reason must be non-empty string")
    var ac := U.to_int_strict(data["applied_count"], 0, U.INT32_MAX)
    if not ac.ok:
        return U.err("mock_import_invalid", "applied_count must be non-negative int")
    if typeof(data["records"]) != TYPE_DICTIONARY:
        return U.err("mock_import_invalid", "records must be a Dictionary")

    var new_records := {}
    var counted_applied := 0
    for rid in data["records"].keys():
        if not U.is_nonempty_string(rid):
            return U.err("mock_import_invalid", "record key must be non-empty string")
        var entry = data["records"][rid]
        if typeof(entry) != TYPE_DICTIONARY:
            return U.err("mock_import_invalid", "record entry must be Dictionary")
        var eek := U.check_exact_keys(entry, ["request", "receipt"])
        if eek != "":
            return U.err("mock_import_invalid", "record[%s] %s" % [rid, eek])
        var rreq = entry["request"]
        var vr := _validate_request(rreq)
        if not vr.ok or rreq["request_id"] != rid:
            return U.err("mock_import_invalid", "record[%s] invalid request: %s" % [rid, vr.message])
        var rrec = entry["receipt"]
        var vrec := validate_receipt(rrec)
        if not vrec.ok or rrec["request_id"] != rid:
            return U.err("mock_import_invalid", "record[%s] invalid receipt: %s" % [rid, vrec.message])
        if rrec["status"] == "applied":
            if not U.deep_equal(rrec["applied_effects"], rreq["effects"]):
                return U.err("mock_import_inconsistent", "record[%s] applied_effects does not match request effects" % rid)
            counted_applied += 1
        new_records[rid] = {
            "request": U.deep_copy(rreq),
            "receipt": U.deep_copy(rrec),
        }

    if counted_applied != ac.value:
        return U.err("mock_import_inconsistent", "applied_count (%d) does not match applied records (%d)" % [ac.value, counted_applied])

    _reject_all = data["reject_all"]
    _reject_reason = data["reject_reason"]
    _applied_count = ac.value
    _records = new_records
    return U.ok()


static func _validate_request(req) -> Dictionary:
    if typeof(req) != TYPE_DICTIONARY:
        return U.err("effect_request_invalid", "EffectRequest must be a Dictionary")
    var ek := U.check_exact_keys(req, ["schema_version", "request_id", "instance_id", "event_id", "outcome_id", "effects"])
    if ek != "":
        return U.err("effect_request_invalid", "EffectRequest %s" % ek)
    var sv := U.to_int_strict(req["schema_version"], SUPPORTED_SCHEMA_VERSION, SUPPORTED_SCHEMA_VERSION)
    if not sv.ok:
        return U.err("effect_request_invalid", "EffectRequest unsupported schema_version")
    for k in ["request_id", "instance_id", "event_id", "outcome_id"]:
        if not U.is_nonempty_string(req[k]):
            return U.err("effect_request_invalid", "EffectRequest '%s' must be non-empty string" % k)
    if typeof(req["effects"]) != TYPE_ARRAY:
        return U.err("effect_request_invalid", "EffectRequest 'effects' must be an array")
    for idx in req["effects"].size():
        var er := Catalog.validate_effect(req["effects"][idx], "EffectRequest.effects[%d]" % idx)
        if not er.ok:
            return er
    return U.ok()


static func validate_receipt(rec) -> Dictionary:
    if typeof(rec) != TYPE_DICTIONARY:
        return U.err("effect_receipt_invalid", "EffectResult must be a Dictionary")
    var ek := U.check_exact_keys(rec, ["request_id", "status", "applied_effects", "reason"])
    if ek != "":
        return U.err("effect_receipt_invalid", "EffectResult %s" % ek)
    if not U.is_nonempty_string(rec["request_id"]):
        return U.err("effect_receipt_invalid", "EffectResult request_id must be non-empty string")
    var st = rec["status"]
    if typeof(st) != TYPE_STRING or not (st == "applied" or st == "rejected"):
        return U.err("effect_receipt_invalid", "EffectResult status must be 'applied' or 'rejected'")
    if typeof(rec["applied_effects"]) != TYPE_ARRAY:
        return U.err("effect_receipt_invalid", "EffectResult applied_effects must be an array")
    if typeof(rec["reason"]) != TYPE_STRING:
        return U.err("effect_receipt_invalid", "EffectResult reason must be a string")
    if st == "rejected":
        if not rec["applied_effects"].is_empty():
            return U.err("effect_receipt_invalid", "rejected EffectResult must have empty applied_effects")
        if rec["reason"] == "":
            return U.err("effect_receipt_invalid", "rejected EffectResult must have non-empty reason")
    return U.ok()
