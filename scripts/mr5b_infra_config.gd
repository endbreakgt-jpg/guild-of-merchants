extends RefCounted

const GOODS_FLAG := "--mr5b2e1a5e"
const GOODS_DEFAULT := "goods8"
const GOODS_18 := "goods18"
const ROAD_LEVEL_FLAG := "--mr5b2e1a5f1"
const ROAD_LEVEL_DEFAULT := "city_rank"
const ROAD_LEVEL_10 := "road10"
const PATH_8 := "res://data/economy_v1/mr/infra_goods.csv"
const PATH_18 := "res://data/economy_v1/mr/infra_goods_18.csv"
const PATH_ROAD_LEVELS := "res://data/economy_v1/mr/infra_road_levels.csv"
const ROAD_LEVEL_MIN := 1
const ROAD_LEVEL_MAX := 10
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


static func road_level_mode(args: PackedStringArray, freight: String, queue_mode: String, pay_mode: String, goods_selection: String) -> String:
    var result := ""
    for arg in args:
        if arg == ROAD_LEVEL_FLAG or arg.begins_with(ROAD_LEVEL_FLAG + "="):
            if result != "" or arg != ROAD_LEVEL_FLAG + "=" + ROAD_LEVEL_10:
                return "invalid"
            result = ROAD_LEVEL_10
    if result == "":
        return ROAD_LEVEL_DEFAULT
    if freight != "infra8" or queue_mode != "i7" or pay_mode != "dispatch" or goods_selection != GOODS_18:
        return "invalid"
    return result


static func goods_path(selection: String) -> String:
    if selection == GOODS_DEFAULT:
        return PATH_8
    if selection == GOODS_18:
        return PATH_18
    return ""


static func road_levels_path(selection: String) -> String:
    if selection == ROAD_LEVEL_10:
        return PATH_ROAD_LEVELS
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


static func road_levels(routes: Array, path := PATH_ROAD_LEVELS) -> Dictionary:
    if routes.is_empty() or path.is_empty() or not FileAccess.file_exists(path):
        return {}
    var known_ids := {}
    for r in routes:
        if not r is Dictionary or not r.has("route_id"):
            return {}
        var rid := str(r.route_id)
        if rid.is_empty() or known_ids.has(rid):
            return {}
        known_ids[rid] = true
    var file := FileAccess.open(path, FileAccess.READ)
    if file == null or file.get_csv_line() != PackedStringArray(["route_id", "level"]):
        return {}
    var parsed := {}
    var valid_levels := ["1", "2", "3", "4", "5", "6", "7", "8", "9", "10"]
    while file.get_position() < file.get_length():
        var row := file.get_csv_line()
        if row.size() != 2:
            return {}
        var rid: String = row[0]
        var lv_str: String = row[1]
        if rid.is_empty() or parsed.has(rid) or not known_ids.has(rid):
            return {}
        if not lv_str in valid_levels:
            return {}
        parsed[rid] = int(lv_str)
    if parsed.size() != known_ids.size():
        return {}
    var result := {}
    for r in routes:
        var rid := str(r.route_id)
        result[rid] = parsed[rid]
    return result


static func capacity_mode(args: PackedStringArray, road_mode: String) -> String:
    var mode_name := "origin"
    for arg in args:
        if arg == "--mr5b2e1a5f2" or arg.begins_with("--mr5b2e1a5f2="):
            if mode_name != "origin" or arg != "--mr5b2e1a5f2=product" or road_mode != ROAD_LEVEL_10:
                return "invalid"
            mode_name = "product"
    return mode_name
