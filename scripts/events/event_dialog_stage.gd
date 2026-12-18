extends RefCounted
## EV-1c-1 会話ステージ拡張 独立状態解決ヘルパー (`scripts/events/event_dialog_stage.gd`)
##
## 責務:
## - 拡張9列CSV (id,seq,speaker,text,portrait,portrait_left,portrait_right,active_side,background)
##   におけるセル構文検証（画像パス・CLEAR・active_side）および行単位の stage 状態解決。
## - 既存 EventRunner / EventConditions / EventMockAdapter には依存しない純粋ロジック。

const U = preload("res://scripts/events/event_util.gd")

const CLEAR_TOKEN := "CLEAR"
const ALLOWED_IMAGE_EXTS := [".png", ".webp", ".jpg", ".jpeg"]
const ALLOWED_ACTIVE_SIDES := ["left", "right", "none"]


## 拡張9列CSV用の画像パス（または CLEAR / 空欄）を厳格に検証する。
## 戻り値: ok 時 {"ok": true, "kind": "empty" | "clear" | "path", "value": String}
static func validate_stage_image_cell(raw_val: String, field_name: String, file_path: String, line_no: int, allow_clear: bool = true) -> Dictionary:
    if raw_val == "":
        return U.ok({"kind": "empty", "value": ""})
    if raw_val == CLEAR_TOKEN:
        if allow_clear:
            return U.ok({"kind": "clear", "value": CLEAR_TOKEN})
        return U.err("csv_bad_stage_clear", "%s:%d: %s does not allow CLEAR" % [file_path, line_no, field_name])
    if raw_val.strip_edges() != raw_val:
        return U.err("csv_bad_stage_path", "%s:%d: %s has leading/trailing whitespace: '%s'" % [file_path, line_no, field_name, raw_val])
    if not is_safe_stage_image_res_path(raw_val):
        return U.err("csv_bad_stage_path", "%s:%d: %s must be safe res:// image path (.png/.webp/.jpg/.jpeg): '%s'" % [file_path, line_no, field_name, raw_val])
    return U.ok({"kind": "path", "value": raw_val})


## プロジェクト内 res:// の安全な画像ファイルパスかを検査する。
## 拒否対象: 空文字、先頭末尾空白、制御文字、バックスラッシュ、res:// 以外（外部URL/user:////絶対等）、
##           ".." / "." セグメント、空セグメント ("//", 末尾 "/")、非画像拡張子。
static func is_safe_stage_image_res_path(path: String) -> bool:
    if path == "" or path.strip_edges() != path:
        return false
    for i in path.length():
        var code: int = path.unicode_at(i)
        if code < 32 or code == 127:
            return false
    if path.find("\\") >= 0:
        return false
    if not path.begins_with("res://"):
        return false
    var rel := path.substr(6)
    if rel == "" or rel.begins_with("/") or rel.ends_with("/") or rel.find("//") >= 0:
        return false
    var parts := rel.split("/", true)
    if parts.is_empty():
        return false
    for part in parts:
        if part == "" or part == "." or part == "..":
            return false
    var fname: String = String(parts[parts.size() - 1]).to_lower()
    for ext in ALLOWED_IMAGE_EXTS:
        if fname.ends_with(ext) and fname.length() > String(ext).length():
            return true
    return false


## active_side セルを検証・正規化する（空欄は "none"、大文字小文字厳密、余分な空白不可）。
static func validate_active_side(raw_val: String, file_path: String, line_no: int) -> Dictionary:
    if raw_val == "":
        return U.ok({"value": "none"})
    if ALLOWED_ACTIVE_SIDES.has(raw_val):
        return U.ok({"value": raw_val})
    return U.err("csv_bad_active_side", "%s:%d: active_side must be left, right, none, or empty, got '%s'" % [file_path, line_no, raw_val])


## 拡張9列CSVの1行を検証し、解決前の内部レコードを作成する。
static func parse_stage_raw_row(cells: Array, seq: int, file_path: String, line_no: int) -> Dictionary:
    var portrait: String = cells[4]
    var p_left: String = cells[5]
    var p_right: String = cells[6]
    var act_raw: String = cells[7]
    var bg: String = cells[8]

    var rp := validate_stage_image_cell(portrait, "portrait", file_path, line_no, false)
    if not rp.ok:
        return rp
    var rl := validate_stage_image_cell(p_left, "portrait_left", file_path, line_no, true)
    if not rl.ok:
        return rl
    var rr := validate_stage_image_cell(p_right, "portrait_right", file_path, line_no, true)
    if not rr.ok:
        return rr
    var ra := validate_active_side(act_raw, file_path, line_no)
    if not ra.ok:
        return ra
    var rb := validate_stage_image_cell(bg, "background", file_path, line_no, true)
    if not rb.ok:
        return rb

    return U.ok({
        "raw_row": {
            "seq": seq,
            "line": line_no,
            "file": file_path,
            "portrait": portrait,
            "portrait_left": p_left,
            "portrait_right": p_right,
            "active_side_raw": act_raw,
            "active_side": ra.value,
            "background": bg,
        }
    })


## 同一 dialog_id 内の（既に seq 整数昇順ソート済みの）raw_rows 配列を解決し、
## 各行に対応する {"left": String, "right": String, "background": String, "active_side": String} 配列を返す。
static func resolve_dialog_stage_sequence(did: String, sorted_raw_rows: Array) -> Dictionary:
    var cur_left := ""
    var cur_right := ""
    var cur_bg := ""
    var resolved: Array = []

    for row_v in sorted_raw_rows:
        var row: Dictionary = row_v
        var p_left: String = row["portrait_left"]
        var p_right: String = row["portrait_right"]
        var p_compat: String = row["portrait"]
        var bg: String = row["background"]
        var act: String = row["active_side"]
        var file_path: String = row["file"]
        var line_no: int = row["line"]
        var seq: int = row["seq"]

        if p_left == CLEAR_TOKEN:
            cur_left = ""
        elif p_left != "":
            cur_left = p_left
        elif p_compat != "":
            cur_left = p_compat

        if p_right == CLEAR_TOKEN:
            cur_right = ""
        elif p_right != "":
            cur_right = p_right

        if bg == CLEAR_TOKEN:
            cur_bg = ""
        elif bg != "":
            cur_bg = bg

        if act == "left" and cur_left == "":
            return U.err("csv_active_side_empty_slot", "%s:%d (%s#%d): active_side='left' requires non-empty portrait_left" % [file_path, line_no, did, seq])
        if act == "right" and cur_right == "":
            return U.err("csv_active_side_empty_slot", "%s:%d (%s#%d): active_side='right' requires non-empty portrait_right" % [file_path, line_no, did, seq])

        resolved.append({
            "left": cur_left,
            "right": cur_right,
            "background": cur_bg,
            "active_side": act,
        })

    return U.ok({"stages": resolved})


## label_dialog_id 用の追加4列すべてが空であることを検証する。
static func validate_label_stage_fields_empty(raw_row: Dictionary, path: String, ldid: String) -> Dictionary:
    for col_v in ["portrait_left", "portrait_right", "active_side_raw", "background"]:
        var col: String = String(col_v)
        if String(raw_row.get(col, "")) != "":
            var disp_col: String = "active_side" if col == "active_side_raw" else col
            return U.err("label_has_stage_fields", "%s: label_dialog_id '%s' must have empty %s" % [path, ldid, disp_col])
    return U.ok()
