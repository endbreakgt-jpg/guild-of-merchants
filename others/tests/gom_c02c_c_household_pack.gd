extends SceneTree


func _initialize() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 1 and ProjectSettings.load_resource_pack(args[0]))
    var master = load("res://scripts/economy_master.gd").new()
    var household = load("res://scripts/household_demand_system.gd").new()
    assert(master.load_profile().ok)
    assert(household.configure(master, "res://data/economy_v1/household/", 120).ok)
    assert(household.get_nominal_projection().size() == 24)
    assert(household.get_substitution_info("DG01").products.size() == 6)
    print("Household PCK load OK")
    quit()
