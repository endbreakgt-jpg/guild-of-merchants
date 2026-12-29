extends "res://others/tests/gom_c02c_mr5b2d_logistics_evaluation_run.gd"


func frame():
    var row: Dictionary = super.frame()
    var prices := {}
    for key in m.core._regional_offers:
        if key.get_slice("/", 2) in ["PR003", "PR042", "PR022", "PR008", "PR083", "PR017"]:
            prices[key] = m.core._regional_offers[key].duplicate(true)
    row["staple"] = prices
    return row
