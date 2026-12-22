extends "res://others/tests/gom_c02c_mr5b2e1a2_carrier_position_run.gd"


func frame():
    var row: Dictionary = super.frame()
    if w.day == 119:
        var b = m.background
        row.launch["queue"] = {"mode":b.queue_mode, "factor":b.daily_factor,
            "preserve":b.preserve, "threshold":b.QueueRule.WAIT}
    return row
