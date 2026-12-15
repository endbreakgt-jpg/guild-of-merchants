extends RefCounted
## MR4 only. A parent owns the only physical lot and all four cash pockets.
const F = preload("res://scripts/finance_system.gd")
const Demand = preload("res://scripts/purpose_order_demand.gd")
const Dispatch = preload("res://scripts/mr5b_dispatch.gd")
const POCKETS = ["goods","first","second","storage"]
var _depots := {}
var _parents := {}
var _seals := {}
var _pending := {}
var _events := []
var error := ""


func configure(w: World) -> bool:
    if not _depots.is_empty():
        return false
    var reader := CsvLoader.new()
    var rows := reader.load_csv_dicts("res://data/warehouses.csv")
    reader.free()
    var master := preload("res://scripts/warehouse_system.gd").master(rows,w.cities)
    if not master.ok or master.definitions.is_empty() or master.definitions != w._warehouse.definitions:
        return false
    _depots = master.definitions
    return true


func snapshot() -> Dictionary:
    return _parents.duplicate(true)


func history() -> Array:
    return _events.duplicate(true)


func capacity(city: String) -> Dictionary:
    var limit: int = _depots.get(city,{}).get("capacity",0)
    var used := 0
    var reserved := 0
    for p in _parents.values():
        if p.hub == city:
            if p.slot == "reserved":
                reserved += p.load
            elif p.slot == "occupied":
                used += p.load
    return {"limit":limit,"used":used,"reserved":reserved,"free":limit-used-reserved}


func assignment(id: String) -> Dictionary:
    for p in _parents.values():
        for job in p.jobs:
            if job.actor == id and not job.done:
                return job.duplicate(true)
    return {}


func load_for(id: String) -> int:
    var job := assignment(id)
    if not job.is_empty():
        var p: Dictionary = _parents[job.parent]
        if p.holder == id:
            return p.load
    return 0
