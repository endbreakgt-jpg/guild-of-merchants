extends RefCounted

const GOODS_FLAG := "--mr5b2e1a5e"
const GOODS_DEFAULT := "goods8"
const GOODS_18 := "goods18"
const PATH_8 := "res://data/economy_v1/mr/infra_goods.csv"
const PATH_18 := "res://data/economy_v1/mr/infra_goods_18.csv"
const EXPECTED_8: Array[String] = [
    "PR001", "PR016", "PR073", "PR053", "PR052", "PR003", "PR022", "PR042",
]
const EXPECTED_18: Array[String] = [
    "PR001", "PR016", "PR073", "PR053", "PR052", "PR003", "PR022", "PR042",
    "PR006", "PR008", "PR019", "PR054", "PR055", "PR067", "PR074", "PR082", "PR083", "PR084",
]


static func mode(args: PackedStringArray) -> String:
    var result := ""
    for arg in args:
        if arg == "--mr5b2e1a5" or arg.begins_with("--mr5b2e1a5="):
            if result != "" or not arg in ["--mr5b2e1a5=legacy", "--mr5b2e1a5=adjacent8", "--mr5b2e1a5=infra8"]:
                return "invalid"
            result = arg.get_slice("=", 1)
    if result == "":
        return "legacy"
    return result


static func goods_mode(args: PackedStringArray, freight: String, queue_mode: String, pay_mode: String) -> String:
    var result := ""
    for arg in args:
        if arg == GOODS_FLAG or arg.begins_with(GOODS_FLAG + "="):
            if result != "" or arg != GOODS_FLAG + "=" + GOODS_18:
                return "invalid"
            result = GOODS_18
    if result == "":
        return GOODS_DEFAULT
    if freight != "infra8" or queue_mode != "i7" or pay_mode != "dispatch":
        return "invalid"
    return result


static func goods_path(selection: String) -> String:
    if selection == GOODS_DEFAULT:
        return PATH_8
    if selection == GOODS_18:
        return PATH_18
    return ""


static func expected_ids(selection: String) -> Array[String]:
    if selection == GOODS_DEFAULT:
        return EXPECTED_8.duplicate()
    if selection == GOODS_18:
        return EXPECTED_18.duplicate()
    return []


static func file_sha256(path: String) -> String:
    if path.is_empty() or not FileAccess.file_exists(path):
        return ""
    return FileAccess.get_sha256(path)


static func goods(products: Dictionary, path := PATH_8, expected: Array = []) -> Dictionary:
    var file := FileAccess.open(path, FileAccess.READ)
    if file == null or file.get_csv_line() != PackedStringArray(["pid"]):
        return {}
    var result := {}
    while file.get_position() < file.get_length():
        var row := file.get_csv_line()
        if row.size() != 1 or result.has(row[0]) or not products.has(row[0]):
            return {}
        var size = products[row[0]].size
        if not size is int or size < 1 or size > 10:
            return {}
        result[row[0]] = size
    if result.is_empty():
        return {}
    if not expected.is_empty() and result.keys() != expected:
        return {}
    return result
