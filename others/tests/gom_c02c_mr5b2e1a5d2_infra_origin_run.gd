extends "res://others/tests/gom_c02c_mr5b2e1a5d_infra_queue_run.gd"


func frame() -> Dictionary:
    var row: Dictionary = super.frame()
    var b = m.background
    if w.day == 119:
        if row.has("launch") and row.launch.has("queue"):
            var unit := "8ticks"
            if b.origin_mode:
                unit = "16ticks"
            row.launch.queue["capacity_unit"] = unit
            row.launch.queue["origin_mode"] = b.origin_mode
    elif b.origin_mode:
        row["capacity_unit"] = "16ticks"
        row["origin_ticks"] = b.shipment.get("origin_ticks", {})
        row["blocked_edges"] = b.shipment.get("blocked_edges", [])
    else:
        row["capacity_unit"] = "8ticks"
    return row
