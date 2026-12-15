extends RefCounted
## EV-1a 独立CSVパーサー（既存CsvLoader/DialogPlayerとは無関係）
##
## 対応: UTF-8、先頭BOM、LF/CRLF、引用符付きセル内の半角カンマ、"" による二重引用符エスケープ。
## 非対応（エラー）: セル内改行（1レコード1物理行）、未終了引用、引用終了後の余分な文字、
##                   非引用セル内の二重引用符、行途中の単独CR。
## 空行は無視。コメント行は定義しない。セル内容はstripしない。

const U = preload("res://scripts/events/event_util.gd")


## text をパースする。
## 戻り値: ok時 {"ok":true, "records":[{"line":int, "cells":PackedStringArray相当のArray}]}
##         NG時 {"ok":false, "code":..., "message":..., "line":int}
static func parse_text(text: String, source: String = "") -> Dictionary:
    var body := text
    if body.begins_with("\ufeff"):
        body = body.substr(1)
    var lines := body.split("\n", true)
    var records: Array = []
    for i in lines.size():
        var line: String = lines[i]
        if line.ends_with("\r"):
            line = line.substr(0, line.length() - 1)
        if line == "":
            continue
        if line.find("\r") >= 0:
            return U.err("csv_bad_line_ending", "%s:%d: stray CR in line" % [source, i + 1], {"line": i + 1})
        var r := _parse_line(line)
        if not r.ok:
            return U.err(r.code, "%s:%d: %s" % [source, i + 1, r.message], {"line": i + 1})
        records.append({"line": i + 1, "cells": r.cells})
    return U.ok({"records": records})


static func _parse_line(line: String) -> Dictionary:
    var cells: Array = []
    var n := line.length()
    var i := 0
    while true:
        # フィールド開始
        if i < n and line[i] == "\"":
            i += 1
            var buf := ""
            var closed := false
            while i < n:
                var c: String = line[i]
                if c == "\"":
                    if i + 1 < n and line[i + 1] == "\"":
                        buf += "\""
                        i += 2
                        continue
                    closed = true
                    i += 1
                    break
                buf += c
                i += 1
            if not closed:
                return U.err("csv_unterminated_quote", "unterminated quoted cell (multi-line cells are not supported)")
            cells.append(buf)
            if i == n:
                break
            if line[i] != ",":
                return U.err("csv_bad_quote", "unexpected character after closing quote")
            i += 1
            if i == n:
                cells.append("")
                break
        else:
            var start := i
            while i < n and line[i] != ",":
                if line[i] == "\"":
                    return U.err("csv_bad_quote", "quote inside unquoted cell")
                i += 1
            cells.append(line.substr(start, i - start))
            if i == n:
                break
            i += 1
            if i == n:
                cells.append("")
                break
    return U.ok({"cells": cells})
