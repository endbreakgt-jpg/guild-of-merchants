extends SceneTree

const Master = preload("res://scripts/economy_master.gd")
const Production = preload("res://scripts/production_system.gd")
const START := 120
const DAYS := 360


func _initialize() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 4)
    var scenario := args[0]
    var restore_midway := args[1] == "restore"
    assert(scenario in ["supplied", "empty", "recovery"] and args[1] in ["continuous", "restore"])
    var schedule: Array = JSON.parse_string(FileAccess.get_file_as_string(args[2]))
    assert(schedule.size() == DAYS)
    var master := Master.new()
    assert(master.load_profile().ok)
    var system := Production.new()
    assert(system.configure(master, START, {}).ok)
    var output := FileAccess.open(args[3], FileAccess.WRITE)
    assert(output != null)
    write(output, {"scenario": scenario, "start": START, "days": DAYS, "restored": restore_midway,
        "nominal": system.get_nominal_projection()})
    var started := Time.get_ticks_usec()
    for offset in range(DAYS):
        if restore_midway and offset == 45:
            var saved := JSON.stringify(system.snapshot(), "", true, true)
            system = Production.new()
            var restored := system.restore(master, JSON.parse_string(saved))
            assert(restored.ok, str(restored))
        var incoming := {}
        if scenario == "supplied" or (scenario == "recovery" and offset >= 180):
            incoming = schedule[offset]
        var result := system.step_day(START + offset, incoming)
        assert(result.ok, str(result))
        write(output, result)
    write(output, {"state": system.snapshot(), "elapsed_usec": Time.get_ticks_usec() - started})
    assert(output.get_error() == OK)
    output.close()
    print("360-day production complete: ", scenario, " ", args[1])
    quit()


func write(file: FileAccess, row: Dictionary) -> void:
    file.store_line(JSON.stringify(row, "", true, true))
