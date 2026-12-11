extends "res://others/tests/gom_c02c_d1_market_run.gd"

const SETTINGS := {"start_day": START, "price_policy": "local_v1",
    "market_reconstruction_mode": "purpose_stock_v1"}
const FLOW_COLUMNS := ["opening", "closing", "incoming", "base_output", "processing_output",
    "processing_input", "maintenance_used", "supplement_used", "current_normal_used", "current_substitute_used",
    "deferred_normal_used", "deferred_substitute_used", "business_used", "public_used", "correction"]
const STOCK_COLUMNS := ["free", "assigned", "last_used", "protected", "handoff",
    "sale_quantity", "purchase_limit", "all_stock_limit", "all_protected_limit"]
const PRICE_COLUMNS := ["mid", "ema", "spread", "bid", "ask"]


func run() -> void:
    var args := OS.get_cmdline_user_args()
    assert(OS.has_environment("XDG_DATA_HOME"))
    seed(40401)
    var world := make_world(settings())
    if args.size() == 2 and args[0] in ["write", "resume"]:
        _resume_case(world, args)
    else:
        assert(args.size() == 4 and args[0].is_valid_int() and args[1] in ["full", "off"])
        var count := args[0].to_int()
        assert(count in [8, 120] and args[3].length() == 40)
        _measure(world, count, args[1] == "full", args[2], args[3])
    world.free()
    quit()


func settings() -> Dictionary:
    return SETTINGS


func header_fields(_world: WorldScript, _checkpoint: Dictionary) -> Dictionary:
    return {}


func detail_fields(_report: Dictionary) -> Dictionary:
    return {}


func footer_fields(_world: WorldScript) -> Dictionary:
    return {}


func _resume_case(world: WorldScript, args: PackedStringArray) -> void:
    if args[0] == "write":
        for date in range(START + 1, START + 5):
            assert(world.step_market_trial_day(date, {}, false).ok)
        var output := FileAccess.open(args[1], FileAccess.WRITE)
        assert(output != null)
        output.store_string(world.make_market_trial_checkpoint_json())
        assert(output.get_error() == OK)
        output.close()
    else:
        var raw := FileAccess.get_file_as_string(args[1])
        var restored := world.restore_market_trial_checkpoint_json(raw)
        assert(restored.ok and world.make_market_trial_checkpoint_json() == raw, str(restored))
    for date in range(START + 5, START + 9):
        assert(world.step_market_trial_day(date, {}, false).ok)
        print("checkpoint ", date, " ", world.make_market_trial_checkpoint_json().sha256_text())
    print("next RNG ", randi())


func _measure(world: WorldScript, count: int, detail: bool, path: String, source: String) -> void:
    var output := FileAccess.open(path, FileAccess.WRITE)
    assert(output != null)
    var start: Dictionary = world.make_market_trial_checkpoint()
    var province := {}
    for cid in world.cities:
        province[cid] = world.get_city_province_id(cid)
    var header := {"observation_schema": 1, "scope": "mr1_purpose_stock", "days": count, "start_day": START,
        "seed": 40401, "detail": detail, "source": source, "engine": Engine.get_version_info().string,
        "settings": world._market_trial_options, "price_parameters": world.get_market_trial_price_parameters(),
        "stock": start.stock, "price": start.price, "funds": start.funds, "purpose": start.purpose_state.rows,
        "products": world.products, "province": province, "master": start.fingerprint,
        "geography": JSON.stringify([world.cities, world.routes, world.city_ports, world._warehouse.definitions], "", true, true).sha256_text(),
        "priority": start.purpose_fingerprint, "price_policy": start.price_fingerprint, "checkpoint_schema": start.schema,
        "columns": {"flows": FLOW_COLUMNS, "balances": STOCK_COLUMNS, "price": PRICE_COLUMNS},
        "opening_digest": world.make_market_trial_checkpoint_json().sha256_text()}
    write(output, header.merged(header_fields(world, start), true))
    var started := Time.get_ticks_usec()
    for date in range(START + 1, START + count + 1):
        var result := world.step_market_trial_day(date, {}, detail)
        assert(result.ok, "Day %s: %s" % [date, result])
        var row := {"day": date, "funds": world._market_trial_funds()}
        if count < 120:
            row["digest"] = world.make_market_trial_checkpoint_json().sha256_text()
        if detail:
            row["flows"] = _columns(result.flows, FLOW_COLUMNS)
            var purpose: Dictionary = result.purpose
            purpose.balances = _columns(purpose.balances, STOCK_COLUMNS)
            row["purpose"] = purpose
            row["price"] = _columns(result.prices, PRICE_COLUMNS)
            row["substitutions"] = result.household.substitutions
            row["household_desired"] = result.household.desired_quantities
            row["household_repayment"] = result.household.repayment_quantities
            row["max_residual"] = result.max_residual
            row.merge(detail_fields(result))
        write(output, row)
    var footer := {"complete": true, "day": world.day, "rng": randi(), "funds": world._market_trial_funds(),
        "final_digest": world.make_market_trial_checkpoint_json().sha256_text(),
        "elapsed_usec": Time.get_ticks_usec() - started}
    write(output, footer.merged(footer_fields(world)))
    assert(output.get_error() == OK)
    output.close()
    print("MR-1 measure complete ", count, " days")

func _columns(source: Dictionary, columns: Array) -> Dictionary:
    var result := {}
    for city in source:
        result[city] = {}
        for pid in source[city]:
            var values := []
            for column in columns:
                values.append(source[city][pid][column])
            result[city][pid] = values
    return result
