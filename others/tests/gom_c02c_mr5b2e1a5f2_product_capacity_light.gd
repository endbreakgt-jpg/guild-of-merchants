extends "res://others/tests/gom_c02c_mr5b2e1a5f1_road_level_light.gd"


func frame() -> Dictionary:
    var row := super.frame()
    if m.background.product_mode:
        if w.day == 119:
            row.launch.queue["capacity_mode"] = "product"
        else:
            row["capacity_mode"] = "product"
            row["resume_used"] = m.background.shipment.resume_used
    return row
