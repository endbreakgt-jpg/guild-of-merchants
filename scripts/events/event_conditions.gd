extends RefCounted
## EV-1a 条件・入力(EventContext)の検証と評価
##
## 条件ノード: {"all":[...]} / {"any":[...]} / {"field":F, "operator":OP, "value":V}
## 空all=true、空any=false。ネスト上限16。欠落フィールドの葉は常にfalse（ne/not_containsも）。
## 任意式・関数・正規表現は扱わない。

const U = preload("res://scripts/events/event_util.gd")

const MAX_DEPTH := 16
const DAY_MAX := 2147483647
const COUNT_MAX := 2147483647

## フィールド型: int_nonneg / string_nonempty / string / number_nonneg / number / string_array
const FIELD_TYPES := {
    "day": "int_nonneg",
    "scope_id": "string_nonempty",
    "city_id": "string",
    "route_id": "string",
    "escort_count": "int_nonneg",
    "money": "number_nonneg",
    "reputation": "number",
    "convoy_condition": "number",
    "world_tags": "string_array",
    "escort_traits": "string_array",
    "flags": "string_array",
}
const REQUIRED_FIELDS := ["day", "scope_id"]

const NUMERIC_OPS := ["eq", "ne", "gt", "ge", "lt", "le"]
const STRING_OPS := ["eq", "ne"]
const ARRAY_OPS := ["contains", "not_contains"]


## contextを検証し、正規化済み深いコピーを返す。
static func validate_context(ctx) -> Dictionary:
    if typeof(ctx) != TYPE_DICTIONARY:
        return U.err("context_invalid", "context must be a Dictionary")
    var out := {}
    for k in ctx.keys():
        if typeof(k) != TYPE_STRING or not FIELD_TYPES.has(k):
            return U.err("context_invalid", "unknown context field '%s'" % str(k))
    for k in REQUIRED_FIELDS:
        if not ctx.has(k):
            return U.err("context_invalid", "missing required context field '%s'" % k)
    for k in ctx.keys():
        var v = ctx[k]
        var ft: String = FIELD_TYPES[k]
        match ft:
            "int_nonneg":
                var r := U.to_int_strict(v, 0, DAY_MAX)
                if not r.ok:
                    return U.err("context_invalid", "context field '%s' must be a non-negative integer" % k)
                out[k] = r.value
            "string_nonempty":
                if not U.is_nonempty_string(v):
                    return U.err("context_invalid", "context field '%s' must be a non-empty string" % k)
                out[k] = v
            "string":
                if typeof(v) != TYPE_STRING:
                    return U.err("context_invalid", "context field '%s' must be a string" % k)
                out[k] = v
            "number_nonneg":
                if not U.is_number(v) or float(v) < 0.0:
                    return U.err("context_invalid", "context field '%s' must be a non-negative finite number" % k)
                out[k] = v
            "number":
                if not U.is_number(v):
                    return U.err("context_invalid", "context field '%s' must be a finite number" % k)
                out[k] = v
            "string_array":
                if not U.is_string_array(v):
                    return U.err("context_invalid", "context field '%s' must be an array of strings" % k)
                out[k] = v.duplicate(true)
    return U.ok({"context": out})


## 条件ノードをロード時検証する。path はエラー表示用。
static func validate_condition(node, path: String, depth: int = 1) -> Dictionary:
    if depth > MAX_DEPTH:
        return U.err("condition_too_deep", "%s: condition nesting exceeds %d" % [path, MAX_DEPTH])
    if typeof(node) != TYPE_DICTIONARY:
        return U.err("condition_invalid", "%s: condition must be an object" % path)
    if node.has("all") or node.has("any"):
        if node.size() != 1:
            return U.err("condition_invalid", "%s: all/any node must have exactly one key" % path)
        var key: String = "all" if node.has("all") else "any"
        var arr = node[key]
        if typeof(arr) != TYPE_ARRAY:
            return U.err("condition_invalid", "%s.%s must be an array" % [path, key])
        for i in arr.size():
            var r := validate_condition(arr[i], "%s.%s[%d]" % [path, key, i], depth + 1)
            if not r.ok:
                return r
        return U.ok()
    var ek := U.check_exact_keys(node, ["field", "operator", "value"])
    if ek != "":
        return U.err("condition_invalid", "%s: %s" % [path, ek])
    var field = node["field"]
    var op = node["operator"]
    var value = node["value"]
    if typeof(field) != TYPE_STRING or not FIELD_TYPES.has(field):
        return U.err("condition_unknown_field", "%s: unknown field '%s'" % [path, str(field)])
    if typeof(op) != TYPE_STRING:
        return U.err("condition_unknown_operator", "%s: operator must be a string" % path)
    var ft: String = FIELD_TYPES[field]
    if ft in ["int_nonneg", "number_nonneg", "number"]:
        if not NUMERIC_OPS.has(op):
            return U.err("condition_unknown_operator", "%s: operator '%s' not allowed for numeric field '%s'" % [path, op, field])
        if not U.is_number(value):
            return U.err("condition_type_mismatch", "%s: value must be a finite number for '%s'" % [path, field])
    elif ft in ["string_nonempty", "string"]:
        if not STRING_OPS.has(op):
            return U.err("condition_unknown_operator", "%s: operator '%s' not allowed for string field '%s'" % [path, op, field])
        if typeof(value) != TYPE_STRING:
            return U.err("condition_type_mismatch", "%s: value must be a string for '%s'" % [path, field])
    else:
        if not ARRAY_OPS.has(op):
            return U.err("condition_unknown_operator", "%s: operator '%s' not allowed for array field '%s'" % [path, op, field])
        if typeof(value) != TYPE_STRING:
            return U.err("condition_type_mismatch", "%s: value must be a string for '%s'" % [path, field])
    return U.ok()


## 検証済み条件を検証済みcontextで評価する（乱数・状態変更なし）。
static func evaluate(node: Dictionary, ctx: Dictionary) -> bool:
    if node.has("all"):
        for c in node["all"]:
            if not evaluate(c, ctx):
                return false
        return true
    if node.has("any"):
        for c in node["any"]:
            if evaluate(c, ctx):
                return true
        return false
    var field: String = node["field"]
    if not ctx.has(field):
        return false
    var a = ctx[field]
    var b = node["value"]
    var op: String = node["operator"]
    match op:
        "eq":
            if U.is_number(a) and U.is_number(b):
                return float(a) == float(b)
            return typeof(a) == typeof(b) and a == b
        "ne":
            if U.is_number(a) and U.is_number(b):
                return float(a) != float(b)
            return typeof(a) == typeof(b) and a != b
        "gt":
            return float(a) > float(b)
        "ge":
            return float(a) >= float(b)
        "lt":
            return float(a) < float(b)
        "le":
            return float(a) <= float(b)
        "contains":
            return (a as Array).has(b)
        "not_contains":
            return not (a as Array).has(b)
    return false
