extends "res://others/tests/gom_c02c_mr5b2e1a5d3_infra_payment_light.gd"


func frame() -> Dictionary:
    var row: Dictionary = super.frame()
    if w.day == 119 and m.goods_selection == "goods18":
        if row.has("launch") and row.launch.has("queue"):
            row.launch.queue["goods_mode"] = m.goods_selection
            row.launch.queue["goods_ids"] = m.goods_ids
            row.launch.queue["goods_csv"] = m.goods_csv_path
            row.launch.queue["goods_csv_sha256"] = m.goods_csv_sha256
    return row
