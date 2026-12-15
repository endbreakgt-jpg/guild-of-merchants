extends RefCounted
## EV-1b 効果表示フォーマッタ（get_view().applied_effects 専用・実経済残高計算なし）
##
## 規則:
## - 符号を明示する（正は '+'、負は '-'、0 は '0'）
## - 未確定単位の状態値には独自単位を付けない
## - 順序を保持し、空配列時は ["変化なし"] を返す


static func format_signed_number(v) -> String:
    var f := float(v)
    if f == 0.0:
        return "0"
    var sign_str := "+" if f > 0.0 else "-"
    var af := absf(f)
    if af == floor(af):
        return "%s%d" % [sign_str, int(af)]
    return "%s%s" % [sign_str, str(af)]


static func format_effect(eff: Dictionary) -> String:
    var t := String(eff.get("type", ""))
    match t:
        "money_delta":
            return "所持金 %sG" % format_signed_number(eff.get("value", 0))
        "cargo_delta":
            var pid := String(eff.get("product_id", ""))
            var qty := format_signed_number(eff.get("quantity", 0))
            return "積荷 %s %s" % [pid, qty]
        "travel_days_delta":
            return "移動日数 %s日" % format_signed_number(eff.get("value", 0))
        "convoy_condition_delta":
            return "商隊状態 %s" % format_signed_number(eff.get("value", 0))
        "reputation_delta":
            return "信用 %s" % format_signed_number(eff.get("value", 0))
        "information_gain":
            return "情報取得 %s" % String(eff.get("information_id", ""))
        "flag_set":
            var fid := String(eff.get("flag_id", ""))
            var val_str := "ON" if bool(eff.get("value", false)) else "OFF"
            return "フラグ %s = %s" % [fid, val_str]
        _:
            return "不明効果 (%s)" % t


static func format_effects_list(applied_effects: Array) -> Array[String]:
    var out: Array[String] = []
    if applied_effects.is_empty():
        out.append("変化なし")
        return out
    for eff in applied_effects:
        if typeof(eff) == TYPE_DICTIONARY:
            out.append(format_effect(eff))
        else:
            out.append("不正効果エントリ")
    return out
