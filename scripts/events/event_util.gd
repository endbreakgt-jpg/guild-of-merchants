extends RefCounted
## EV-1a 共通イベント実行基盤: 共通ヘルパー（グローバルclass_nameなし。preloadで使用）
##
## - 結果辞書: { "ok": bool, "code": String, "message": String, ... }
## - JSON由来のfloatを、有限かつ整数値の場合のみintへ正規化する。
## - bool/文字列の暗黙変換は行わない。

const INT32_MAX := 2147483647


static func ok(extra: Dictionary = {}) -> Dictionary:
    var r := {"ok": true, "code": "", "message": ""}
    for k in extra:
        r[k] = extra[k]
    return r


static func err(code: String, message: String, extra: Dictionary = {}) -> Dictionary:
    var r := {"ok": false, "code": code, "message": message}
    for k in extra:
        r[k] = extra[k]
    return r


static func is_number(v) -> bool:
    var t := typeof(v)
    if t == TYPE_INT:
        return true
    if t == TYPE_FLOAT:
        return is_finite(v)
    return false


## 整数フィールド用。int、又は有限かつ整数値のfloatのみ受理し、[lo, hi]を検査する。
## 戻り値: {"ok": bool, "value": int}
static func to_int_strict(v, lo: int, hi: int) -> Dictionary:
    var t := typeof(v)
    var iv := 0
    if t == TYPE_INT:
        iv = v
    elif t == TYPE_FLOAT:
        if not is_finite(v):
            return {"ok": false, "value": 0}
        if v != floor(v):
            return {"ok": false, "value": 0}
        # 範囲外floatのint変換による桁あふれを避けるため先にfloatで範囲検査する
        if v < float(lo) or v > float(hi):
            return {"ok": false, "value": 0}
        iv = int(v)
    else:
        return {"ok": false, "value": 0}
    if iv < lo or iv > hi:
        return {"ok": false, "value": 0}
    return {"ok": true, "value": iv}


## 有限数フィールド用。int/有限floatのみ。abs_limit>0なら絶対値上限も検査。
static func to_number_strict(v, abs_limit: float = -1.0) -> Dictionary:
    if not is_number(v):
        return {"ok": false, "value": 0.0}
    if abs_limit >= 0.0 and absf(float(v)) > abs_limit:
        return {"ok": false, "value": 0.0}
    return {"ok": true, "value": v}


static func is_nonempty_string(v) -> bool:
    return typeof(v) == TYPE_STRING and String(v) != ""


static func is_string_array(v) -> bool:
    if typeof(v) != TYPE_ARRAY:
        return false
    for e in v:
        if typeof(e) != TYPE_STRING:
            return false
    return true


## Dictionaryのキー集合が allowed と完全一致するか。不一致なら説明文字列、一致なら""。
static func check_exact_keys(d: Dictionary, allowed: Array) -> String:
    for k in d.keys():
        if typeof(k) != TYPE_STRING:
            return "non-string key"
        if not allowed.has(k):
            return "unknown key '%s'" % k
    for k in allowed:
        if not d.has(k):
            return "missing key '%s'" % k
    return ""


static func deep_copy(v):
    var t := typeof(v)
    if t == TYPE_DICTIONARY or t == TYPE_ARRAY:
        return v.duplicate(true)
    return v


## 深い比較。数値はint/floatを問わず値で比較（JSON往復でintがfloatになるため）。
## bool・文字列・null等は型も一致が必要。
static func deep_equal(a, b) -> bool:
    var ta := typeof(a)
    var tb := typeof(b)
    if (ta == TYPE_INT or ta == TYPE_FLOAT) and (tb == TYPE_INT or tb == TYPE_FLOAT):
        return float(a) == float(b)
    if ta != tb:
        return false
    if ta == TYPE_DICTIONARY:
        if a.size() != b.size():
            return false
        for k in a.keys():
            if not b.has(k):
                return false
            if not deep_equal(a[k], b[k]):
                return false
        return true
    if ta == TYPE_ARRAY:
        if a.size() != b.size():
            return false
        for i in a.size():
            if not deep_equal(a[i], b[i]):
                return false
        return true
    return a == b


## 64bit整数を十進文字列化（JSON精度喪失回避）。
static func int64_to_string(v: int) -> String:
    return str(v)


## 十進文字列 → int64。正準形（先頭ゼロなし、"-0"なし、範囲内）のみ受理。
static func string_to_int64(s) -> Dictionary:
    if typeof(s) != TYPE_STRING:
        return {"ok": false, "value": 0}
    var str_v: String = s
    if str_v == "" or str_v.length() > 20:
        return {"ok": false, "value": 0}
    var re := RegEx.new()
    re.compile("^(0|-?[1-9][0-9]*)$")
    if re.search(str_v) == null:
        return {"ok": false, "value": 0}
    var iv: int = str_v.to_int()
    # to_intは範囲外で飽和/警告するため往復一致で厳密判定
    if str(iv) != str_v:
        return {"ok": false, "value": 0}
    return {"ok": true, "value": iv}
