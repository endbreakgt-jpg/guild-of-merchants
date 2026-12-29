extends RefCounted

const FLAG = "--mr5b2e1a5d"
const PAY_FLAG = "--mr5b2e1a5d3"
const PAY_ARRIVAL = "arrival"
const PAY_DISPATCH = "dispatch"
const WAIT = 7
const MODES = ["i2", "i3", "i4", "i5", "i6", "i7", "i8"]
const ORIGIN_MODES = ["i6", "i7", "i8"]


static func mode(args: PackedStringArray, freight: String) -> String:
    var value := ""
    for arg in args:
        if arg == FLAG or arg.begins_with(FLAG+"="):
            if freight != "infra8" or value != "" or not arg in [
                    FLAG+"=i2", FLAG+"=i3", FLAG+"=i4", FLAG+"=i5",
                    FLAG+"=i6", FLAG+"=i7", FLAG+"=i8"]:
                return "invalid"
            value = arg.get_slice("=", 1)
    if value.is_empty():
        return "i2"
    return value


static func payment_mode(args: PackedStringArray, freight: String, queue_mode_value: String) -> String:
    var value := ""
    for arg in args:
        if arg == PAY_FLAG or arg.begins_with(PAY_FLAG+"="):
            if freight != "infra8" or queue_mode_value != "i7" or value != "" or arg != PAY_FLAG+"="+PAY_DISPATCH:
                return "invalid"
            value = PAY_DISPATCH
    if value.is_empty():
        return PAY_ARRIVAL
    return value


static func is_origin(value: String) -> bool:
    return value in ORIGIN_MODES


static func unit_ticks(value: String) -> int:
    if is_origin(value):
        return 16
    return 8


static func min_cap(value: String) -> int:
    if is_origin(value):
        return 160
    return 80


# Legacy (8-tick): i2/i4=1, i3/i5=2.
# Origin-keyed (16-tick, add = multiplier * rank2): i8=1 (S), i6=2 (2S), i7=4 (4S).
static func multiplier(value: String) -> int:
    if value == "i7":
        return 4
    if value in ["i3", "i5", "i6"]:
        return 2
    return 1


static func preserve_enabled(value: String) -> bool:
    return value in ["i4", "i5", "i6", "i7", "i8"]


static func valid(roads: Dictionary, sizes: Dictionary, factor: int, value := "i2") -> bool:
    if sizes.is_empty() or not value in MODES or factor <= 0:
        return false
    var unit: int = unit_ticks(value)
    var floor_cap: int = min_cap(value)
    var largest: int = sizes.values().max() * unit
    for road in roads.values():
        if maxi(floor_cap, 7 * factor * road.rank2) < largest:
            return false
    return true
