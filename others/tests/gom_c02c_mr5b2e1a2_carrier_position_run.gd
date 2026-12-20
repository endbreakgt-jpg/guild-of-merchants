extends "res://others/tests/gom_c02c_mr5b2e1_staple_diagnosis_run.gd"


func frame():
    var row: Dictionary = super.frame()
    if w.day == 119:
        m.position_observe = not OS.get_cmdline_user_args().has("--quiet-position")
        var visits := {}
        for id in m.npc_intel:
            visits[id] = m.npc_intel[id].history()[0].keys()
        row["launch"] = {"mode": m.position_mode, "placement": m.placement,
            "visits": visits, "nominal": m.core.get_nominal()}
    return row
