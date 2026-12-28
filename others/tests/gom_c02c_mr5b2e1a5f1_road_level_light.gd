extends "res://others/tests/gom_c02c_mr5b2e1a5e_infra_goods_light.gd"


func frame() -> Dictionary:
    var row: Dictionary = super.frame()
    if w.day == 119 and m.road_level_mode == "road10":
        if row.has("launch") and row.launch.has("queue"):
            row.launch.queue["road_level_mode"] = m.road_level_mode
            row.launch.queue["road_levels_csv"] = m.road_levels_csv_path
            row.launch.queue["road_levels_csv_sha256"] = m.road_levels_csv_sha256
            row.launch.queue["road_levels"] = m.road_levels.duplicate()
    return row
