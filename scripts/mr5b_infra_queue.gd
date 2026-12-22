extends RefCounted

const FLAG = "--mr5b2e1a5d"
const WAIT = 7


static func mode(args: PackedStringArray, freight: String) -> String:
    var value := ""
    for arg in args:
        if arg == FLAG or arg.begins_with(FLAG+"="):
            if freight != "infra8" or value != "" or not arg in [
                    FLAG+"=i2", FLAG+"=i3", FLAG+"=i4", FLAG+"=i5"]:
                return "invalid"
            value = arg.get_slice("=", 1)
    if value.is_empty():
        return "i2"
    return value


static func multiplier(value: String) -> int:
    if value in ["i3", "i5"]:
        return 2
    return 1


static func valid(roads: Dictionary, sizes: Dictionary, factor: int) -> bool:
    var largest: int = sizes.values().max()*8
    for road in roads.values():
        if maxi(80,7*factor*road.rank2) < largest:
            return false
    return true
