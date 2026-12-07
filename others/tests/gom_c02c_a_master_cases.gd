extends SceneTree

const Master = preload("res://scripts/economy_master.gd")


func _initialize() -> void:
    call_deferred("run")


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(args.size() == 2, "Expected fixture manifest and snapshot path")
    assert(OS.has_environment("XDG_DATA_HOME") and not DirAccess.dir_exists_absolute("user://saves"),
        "Use a fresh isolated XDG_DATA_HOME for the save fixture")
    var fixtures: Array = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
    var master := Master.new()
    assert(not master.has_catalog() and master.snapshot().is_empty())
    assert(not master.load_profile(fixtures[0].path).ok and master.snapshot().is_empty())
    var result := master.load_profile()
    assert(result.ok, str(result.errors))
    var canonical := master.snapshot()
    var snapshot_file := FileAccess.open(args[1], FileAccess.WRITE)
    snapshot_file.store_string(JSON.stringify(canonical, "", false, true))
    snapshot_file.close()

    for fixture in fixtures:
        result = master.load_profile(fixture.path)
        assert(result.ok == fixture.ok, "%s: %s" % [fixture.name, result])
        if fixture.ok:
            assert(master.get_product("PR094").carry_size == 1)
            assert(master.get_base_type("B_EXTRA").status == "dormant")
            assert(master.get_base_type("B_EXTRA").outputs[0].qty_per_B == null)
            assert(master.get_requirements("B_EXTRA").is_empty())
            assert(master.get_product("PR081").carry_size == null)
            assert(master.get_product("PR001").name == "丸太")
            result.counts.products = 0
            assert(master.snapshot().products.size() == 94)
        else:
            for error in result.errors:
                assert(error.file == fixture.file and not error.reason.is_empty(), "%s: %s" % [fixture.name, error])
                assert(error.row >= 0 and error.has("column") and error.has("key"))
            assert(not result.errors.is_empty() and master.snapshot() == canonical, fixture.name)
        print(fixture.name + " OK")
    assert(master.load_profile().ok and master.snapshot() == canonical)
    assert(master.get_product("PR094").is_empty())
    assert(master.get_city("RE9999").is_empty())
    assert(master.get_consumer_profile("missing").is_empty())
    assert(master.get_base_type("missing").is_empty() and master.get_processing_type("missing").is_empty())
    assert(master.get_recipe("SOAP", 3).is_empty())
    assert(master.get_base_placement("RE0001", "missing").is_empty())
    assert(master.get_processing_placement("RE0001", "missing").is_empty())
    assert(master.get_requirements("missing").is_empty())

    var soap := master.get_processing_type("SOAP")
    assert(soap.recipes[1].recipe_no == 2 and soap.recipes[1].inputs[1].product_id == "PR072")
    soap.recipes[1].inputs[1].qty_per_output = 1000.0
    assert(is_equal_approx(master.get_recipe("SOAP", 2).inputs[1].qty_per_output, 0.8))
    assert(master.get_base_type("B_DAIRY").outputs.size() == 4)
    assert(master.get_base_type("B_BEE").outputs.size() == 2)
    assert(master.get_base_type("B_SEA_FISH").outputs.size() == 2)
    assert(master.get_base_type("B_HORSE").status == "held")
    assert(is_equal_approx(master.get_base_type("B_HORSE").outputs[0].qty_per_B, 0.02))
    assert(master.get_recipe("JEWEL", 1).inputs.size() > 0 and master.get_processing_type("JEWEL").status == "dormant")
    var grains := master.get_base_placement("RE0001", "B_GRAIN")
    assert(grains.grain_outputs.size() == 4)
    grains.grain_outputs.clear()
    assert(master.get_base_placement("RE0001", "B_GRAIN").grain_outputs.size() == 4)
    var highmoor := master.get_processing_placement("RE0004", "SOAP")
    assert(highmoor.recipe_shares[0].share_pct == 100.0 and highmoor.recipe_shares[1].share_pct == 0.0)
    var node13 := master.get_processing_placement("RE0013", "SOAP")
    assert(node13.recipe_shares[0].share_pct == 62.5 and node13.recipe_shares[1].share_pct == 37.5)
    var smith := master.get_processing_placement("RE0016", "SMITH")
    assert(smith.recipe_shares[0].share_pct == 80.0 and smith.recipe_shares[1].share_pct == 20.0)
    var requirements := master.get_requirements("B_GRAIN")
    assert(requirements[0].kind == "maintenance" and requirements[0].period_days == 30)
    requirements[0].period_days = 0
    assert(master.get_requirements("B_GRAIN")[0].period_days == 30)
    var copied := master.snapshot()
    copied.products.PR001.name = "changed"
    assert(master.snapshot() == canonical and master.get_product("PR001").name == "丸太")
    await check_save2(master)
    print("Master cases complete: %d isolated fixtures" % fixtures.size())
    quit()


# Same minimal version-2 shape used by gom_c01b3a_industry_demand_cases.gd.
func check_save2(master: RefCounted) -> void:
    var world = load("res://scenes/world.tscn").instantiate()
    root.add_child(world)
    await process_frame
    var path: String = world._slot_path(4)
    assert(DirAccess.make_dir_recursive_absolute(path.get_base_dir()) == OK)
    var file := FileAccess.open(path, FileAccess.WRITE)
    assert(file != null)
    file.store_string(JSON.stringify({
        "meta": {"ver": 2, "day": world.day, "demand_model": world.demand_save_model()},
        "state": {"day": world.day, "player": world.player, "stock": world.stock}
    }, "", false, true))
    file.close()
    assert(world.get_slot_summary(4).status == "valid")
    var before: Dictionary = master.snapshot()
    world.logistics_demand_mode = "demand_v1"
    world.logistics_demand_days = 9.0
    assert(world.load_from_slot(4), world.save_message)
    assert(world.logistics_demand_mode == "legacy" and world.logistics_demand_days == 5.0)
    assert(world.products.size() == 36 and master.snapshot() == before)
    world.free()
    print("A11-save2 fixture OK")
