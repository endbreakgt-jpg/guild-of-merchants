extends "res://others/tests/gom_c02c_mr5b2e1a5d2_infra_origin_light.gd"


func frame() -> Dictionary:
    var row: Dictionary = super.frame()
    var b = m.background
    if w.day == 119:
        if row.has("launch") and row.launch.has("queue"):
            row.launch.queue["payment_mode"] = b.payment_mode
    elif b.dispatch_payment:
        row["payment_mode"] = b.payment_mode
    return row
