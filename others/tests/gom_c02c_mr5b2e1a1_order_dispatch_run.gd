extends "res://others/tests/gom_c02c_mr5b2e1_staple_diagnosis_run.gd"

func frame():
    var snapshot: Dictionary = super.frame()
    preload("res://others/tests/gom_c02c_mr5b2e1a1_order_dispatch_probe.gd").log95("end",[w.day])
    return snapshot
