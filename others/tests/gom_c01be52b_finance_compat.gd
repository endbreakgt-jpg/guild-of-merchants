extends SceneTree

func _initialize() -> void:
    call_deferred("run")

func run() -> void:
    var args := OS.get_cmdline_user_args()
    var w = load("res://scenes/world.tscn").instantiate()
    for child in w.get_children():
        child.free()
    root.add_child(w)
    await process_frame
    if args[0] == "write":
        assert(OS.has_environment("XDG_DATA_HOME"))
        assert(not FileAccess.file_exists(w._slot_path(1)))
        seed(40401)
        w.init_traders()
        assert(w.player_buy("PR002", 1))
        assert(w.save_to_slot(1))
        print("WRITTEN ", w.player.cash, " ", w.player.cargo)
    else:
        assert(w.load_from_slot(1), w.save_message)
        assert(w.player.cargo.get("PR002") == 1 and w.player.cash < 500)
        print("RESTORED ", w.player.cash, " ", w.player.cargo)
    quit()
