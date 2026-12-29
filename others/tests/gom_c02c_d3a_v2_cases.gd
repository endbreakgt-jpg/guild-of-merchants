extends SceneTree
## Run "write" on the actual historical v2 implementation; read the same file on both modern trees.

const WorldScript = preload("res://scripts/world.gd")
const SLOT := 85


func _initialize() -> void:
    call_deferred("_run")


func _run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 2 and OS.has_environment("XDG_DATA_HOME"))
    seed(40401)
    var w = WorldScript.new()
    root.add_child(w)
    var path: String = w._slot_path(SLOT)
    if args[0] == "write":
        assert(w.save_to_slot(SLOT))
        var result: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
        assert(result.meta.ver == 2)
        assert(DirAccess.copy_absolute(path, args[1]) == OK)
        print("Historical v2 save written")
    else:
        assert(args[0] == "read")
        assert(DirAccess.make_dir_recursive_absolute(path.get_base_dir()) == OK)
        assert(DirAccess.copy_absolute(args[1], path) == OK)
        var old: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
        assert(old.meta.ver == 2)
        var before := FileAccess.get_sha256(path)
        assert(w.get_slot_summary(SLOT).status == "valid")
        assert(w.load_from_slot(SLOT))
        assert(FileAccess.get_sha256(path) == before)
        assert(w.day == old.meta.day and w.player.city == old.meta.player_city)
        assert(is_equal_approx(w.player.cash, old.meta.player_cash))
        assert(w.save_to_slot(SLOT + 1))
        assert(w.load_from_slot(SLOT + 1))
        var migrated: Dictionary = w._make_save_payload()
        assert(migrated.meta.ver == 3)
        migrated.meta.erase("saved_at")
        print("v2 migrated digest ", JSON.stringify(migrated, "", true, true).sha256_text())
    w.free()
    quit()
