extends "res://others/tests/gom_c02c_mr3_regional_price_run.gd"


func settings() -> Dictionary:
    return SETTINGS.merged({"market_reconstruction_mode": MARKET.Local.MODE}, true)


func _measure(world: WorldScript, count: int, detail: bool, path: String, source: String) -> void:
    var output := FileAccess.open(path, FileAccess.WRITE)
    assert(output != null)
    var start := world.make_market_trial_checkpoint()
    var prod = world._market_trial._production
    var header := {"scope": "mr3a_local_supply", "observation_schema": 1, "days": count, "start_day": START,
        "local_policy": start.local_fingerprint, "model": {"base": prod._model.base, "recipes": prod._model.recipes, "maintenance": prod._model.maintenance},
        "seed": 40401, "detail": detail, "source": source, "engine": Engine.get_version_info().string,
        "settings": world._market_trial_options, "price_parameters": world.get_market_trial_price_parameters(),
        "stock": start.stock, "price": start.price, "funds": start.funds,
        "nominal": world.get_market_trial_nominal(), "master": start.fingerprint,
        "geography": JSON.stringify([world.cities, world.routes, world.city_ports, world._warehouse.definitions], "", true, true).sha256_text(),
        "priority": start.purpose_fingerprint, "order_fingerprint": start.order_fingerprint,
        "offer_fingerprint": start.offer_fingerprint, "checkpoint_schema": start.schema,
        "opening_digest": world.make_market_trial_checkpoint_json().sha256_text()}
    if detail:
        header.merge({"structure": world.get_market_trial_regional_structure(), "margins": world.get_market_trial_regional_margins(),
            "opening_book": _book(start.purpose_orders),
            "columns": {"flows": FLOW_COLUMNS, "balances": STOCK_COLUMNS, "offer": OFFERS, "order": ORDER, "events": EVENTS}})
    write(output, header)
    var started := Time.get_ticks_usec()
    for date in range(START + 1, START + count + 1):
        var frame := world.step_market_trial_day(date, {}, detail)
        if not frame.ok:
            push_error("MR-3 Day %d: %s" % [date, frame.error])
            output.close()
            quit(1)
            return
        var row := {"day": date, "funds": world._market_trial_funds()}
        if count < 120:
            row["digest"] = world.make_market_trial_checkpoint_json().sha256_text()
        if detail:
            row.merge(_observations(frame))
            row["maintenance"] = world._market_trial._production.snapshot().maintenance
        write(output, row)
    var footer := {"complete": true, "day": world.day, "rng": randi(), "funds": world._market_trial_funds(),
        "final_digest": world.make_market_trial_checkpoint_json().sha256_text(),
        "elapsed_usec": Time.get_ticks_usec() - started}
    write(output, footer)
    assert(output.get_error() == OK)
    output.close()
    print("MR-3 measure complete ", count, " days")


func _observations(frame: Dictionary) -> Dictionary:
    var row := super._observations(frame)
    var forecast := {}
    for key in frame.purpose_orders.buy:
        var item: Dictionary = frame.purpose_orders.buy[key]
        var f: Dictionary = item.forecast
        forecast[key] = [item.intent.lead, item.intent.window, f.processing, f.requested, f.deficit,
            f.free, f.local, f.raw, f.trigger, f.small_net, item.without_suppression_qty, f.first_short]
    row.erase("without_suppression_open")
    row.merge({"external": frame.external, "forecast": forecast, "simulation": frame.purpose_orders.local_trace,
        "suppression": frame.purpose_orders.suppression})
    return row
