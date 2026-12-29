extends SceneTree


func _initialize() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 2 and ProjectSettings.load_resource_pack(args[0]))
    var master = load("res://scripts/economy_master.gd").new()
    assert(master.load_profile().ok)
    var household = load("res://scripts/household_demand_system.gd").new()
    assert(household.configure(master, "res://data/economy_v1/household/", 120).ok)
    assert(FileAccess.get_sha256("res://data/economy_v1/service_requirements.csv") == args[1])
    print("D-1 market PCK OK")
    quit()
