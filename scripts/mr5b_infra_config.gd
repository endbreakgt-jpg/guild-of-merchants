extends RefCounted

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


static func goods(products: Dictionary, path := "res://data/economy_v1/mr/infra_goods.csv") -> Dictionary:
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
    return result
