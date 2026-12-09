extends Control
## Sandbox uses the real map and native Godot controls. Legacy HUD/Story stay separate.

const MapView = preload("res://scripts/map_layer.gd")
const ContractPanel = preload("res://scripts/d3b_contract_panel.gd")
var world: World
var _title := Label.new()
var _notice := Label.new()
var _market_status := Label.new()
var _market := ItemList.new()
var _cargo := ItemList.new()
var _cities := OptionButton.new()
var _quantity := SpinBox.new()
var _direction := OptionButton.new()
var _quote_details := Label.new()
var _confirm := Button.new()
var _move := Button.new()
var _prepare := Button.new()
var _day := Button.new()
var _turn := Button.new()
var _map_switch := Button.new()
var _contracts_button: Button
var _contracts_panel: ContractPanel
var _market_pane: VBoxContainer
var _contract_notice: Label
var _map_container := SubViewportContainer.new()
var _map := MapView.new()
var _quote := {}
var _move_quote := {}
var _pid := ""
var _city := ""
var _map_mode := false
var _refreshing := false


func _button(bar: Container, button: Button, title: String, action: Callable) -> void:
    button.text = title
    button.pressed.connect(action)
    bar.add_child(button)


func _ready() -> void:
    set_anchors_and_offsets_preset(PRESET_FULL_RECT)
    var background := PanelContainer.new()
    background.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
    add_child(background)
    var margin := MarginContainer.new()
    for edge in ["left", "right", "top", "bottom"]:
        margin.add_theme_constant_override("margin_" + edge, 14)
    background.add_child(margin)
    var root_box := VBoxContainer.new()
    margin.add_child(root_box)
    root_box.add_child(_title)
    var buttons := HBoxContainer.new()
    root_box.add_child(buttons)
    _button(buttons, _day, "翌日まで待機", func(): _advance(false))
    _button(buttons, _turn, "1ターン待機", func(): _advance(true))
    _button(buttons, _map_switch, "MAPへ", _toggle_map)
    _button(buttons, _prepare, "移動準備", _prepare_move)
    _button(buttons, _move, "確認して出発", _travel)
    root_box.add_child(_notice)
    _notice.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    var body := HSplitContainer.new()
    body.size_flags_vertical = SIZE_EXPAND_FILL
    root_box.add_child(body)
    var left := VBoxContainer.new()
    _market_pane = left
    left.custom_minimum_size.x = 435
    body.add_child(left)
    left.add_child(_cities)
    for city in world.cities:
        _cities.add_item(world.get_city_name(city))
        _cities.set_item_metadata(_cities.item_count - 1, city)
    _cities.item_selected.connect(func(index): _select_city(str(_cities.get_item_metadata(index))))
    left.add_child(_market_status)
    left.add_child(_market)
    _market.size_flags_vertical = SIZE_EXPAND_FILL
    _market.item_selected.connect(func(index): _select_product(str(_market.get_item_metadata(index))))
    var trade_bar := HBoxContainer.new()
    left.add_child(trade_bar)
    _direction.add_item("購入")
    _direction.add_item("売却")
    _direction.item_selected.connect(func(_index): _refresh_quote())
    trade_bar.add_child(_direction)
    _quantity.min_value = 1
    _quantity.step = 1
    _quantity.value_changed.connect(func(_qty): _render_quote())
    trade_bar.add_child(_quantity)
    _button(trade_bar, _confirm, "売買を確定", _trade)
    _quote_details.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    left.add_child(_quote_details)
    left.add_child(_cargo)
    _cargo.custom_minimum_size.y = 92
    _cargo.item_selected.connect(func(index):
        _direction.select(1)
        _select_product(str(_cargo.get_item_metadata(index))))

    if world._player_contracts != null:
        _contracts_button = Button.new()
        _button(buttons, _contracts_button, "契約", _toggle_contracts)
        _contract_notice = Label.new()
        _contract_notice.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        root_box.add_child(_contract_notice)
        world.supply_event.connect(func(_city_id, _product_id, _qty, mode, message):
            if mode == "system" and str(message).begins_with("契約 "):
                _contract_notice.text = str(message))
        _contracts_panel = ContractPanel.new()
        _contracts_panel.world = world
        _contracts_panel.hide()
        body.add_child(_contracts_panel)
        _contracts_panel.close_requested.connect(_close_contracts)
        _contracts_panel.destination_requested.connect(func(city):
            _toggle_map()
            _select_city(city)
            _prepare.grab_focus())
    body.add_child(_map_container)
    _map_container.stretch = true
    _map_container.custom_minimum_size = Vector2(500, 350)
    var map_viewport := SubViewport.new()
    map_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
    _map_container.add_child(map_viewport)
    _map.world = world
    _map.base_map_path = "res://ui/back/WorldMap.png"
    _map.preview_path_on_hover = false
    _map.probe_enabled = false
    _map.pick_policy = 2 # Browsing any city is allowed. Travel still checks a single adjacent road.
    map_viewport.add_child(_map)
    _map.city_picked.connect(_select_city)
    _map.set_map_input_enabled(false)
    _map.begin_pick_for_player()
    _map_container.resized.connect(func(): _map.set_viewport_override_size(Vector2i(_map_container.size)))
    world.world_updated.connect(_refresh)
    world.player_arrived.connect(func(city):
        _city = city
        _map.begin_pick_for_player())
    _city = world.player.city
    _refresh()
    _day.grab_focus()


func _select_city(city: String) -> void:
    if not world.cities.has(city):
        return
    _city = city
    _pid = ""
    _move_quote.clear()
    _refresh()


func _select_product(pid: String) -> void:
    if _refreshing:
        return
    if _city != world.player.city:
        return
    _pid = pid
    _refresh_quote()


func _toggle_contracts() -> void:
    if _contracts_panel.visible:
        _close_contracts()
        return
    _move_quote.clear()
    _market_pane.hide()
    _contracts_panel.open_board()
    _refresh()


func _close_contracts() -> void:
    if _contracts_panel == null or not _contracts_panel.visible:
        return
    _contracts_panel.hide()
    _market_pane.show()
    _refresh()
    if not _contracts_button.disabled:
        _contracts_button.grab_focus()


func _toggle_map() -> void:
    _close_contracts()
    _map_mode = not _map_mode
    _move_quote.clear()
    _map.set_map_input_enabled(_map_mode and not world.player.enroute)
    _map_switch.text = "都市画面へ" if _map_mode else "MAPへ"
    if not _map_mode:
        _city = world.player.city
    _refresh()


func _unhandled_key_input(event: InputEvent) -> void:
    if not event.is_action_pressed("ui_cancel"):
        return
    if _contracts_panel != null and _contracts_panel.visible:
        _close_contracts()
        get_viewport().set_input_as_handled()
    elif _map_mode and not _map_switch.disabled:
        _toggle_map()
        _map_switch.grab_focus()
        get_viewport().set_input_as_handled()


func _advance(one_turn: bool) -> void:
    _move_quote.clear()
    if one_turn:
        world.step_one_turn()
    else:
        world.step_one_day()


func _prepare_move() -> void:
    _move_quote = world.d3a_quote_move(_city)
    if not _move_quote.ok:
        _notice.text = str(_move_quote.error)
        _move.disabled = true
        return
    var fees: Dictionary = _move_quote.breakdown
    _notice.text = "%sへ %d日 / 旅費 %.3fG（サービス %.3f / 税 %.3f / toll %.3f）" % [
        world.get_city_name(_city), _move_quote.days, _move_quote.need, fees.travel, fees.tax, fees.toll]
    _move.disabled = false


func _travel() -> void:
    var result := world.d3a_depart(_move_quote)
    _move_quote.clear()
    if result.ok:
        _notice.text = "到着予定 Day %d。日付を進めてください。" % result.arrival_day
    else:
        _notice.text = str(result.error)
    _move.disabled = true


func _refresh() -> void:
    var stopped := not world.d3a_stop_reason().is_empty()
    var travelling: bool = world.player.enroute
    var local: bool = not travelling and _city == world.player.city
    _refreshing = true
    _day.disabled = stopped
    _turn.disabled = stopped
    _map_switch.disabled = stopped
    var contracts_visible := _contracts_panel != null and _contracts_panel.visible
    if _contracts_button != null:
        _contracts_button.disabled = stopped or travelling or _map_mode or not local
        _contracts_button.text = "契約を閉じる" if contracts_visible else "契約"
        if contracts_visible and _contracts_button.disabled:
            _contracts_panel.hide()
            _market_pane.show()
            contracts_visible = false
        if contracts_visible:
            _contracts_panel.render()
    _prepare.disabled = stopped or travelling or contracts_visible or _city == world.player.city
    _move.disabled = _move_quote.is_empty() or stopped or travelling
    _map.set_map_input_enabled(_map_mode and not stopped and not travelling)
    _title.text = "D-3a sandbox  %s  Day %d / Turn %d  %s  %.3fG  積載 %d/%d" % [
        world._market_trial_options.order_quantity_policy, world.day, world.turn, world.get_city_name(world.player.city),
        world.player.cash, world._cargo_used(world.player), world.player.cap]
    if stopped:
        _notice.text = world.d3a_stop_reason()
    elif travelling:
        _notice.text = "%sへ移動中 / Day %d 到着予定" % [world.get_city_name(world.player.dest), world.player.arrival_day]
    elif _move_quote.is_empty():
        _notice.text = "契約・護衛・水運・腐敗・通常保存は対象外。遠隔情報は観測日を確認してください。"
        if _contracts_button != null:
            _notice.text = "商品調達は現在地の「契約」から受諾できます。護衛・水運・腐敗・通常保存は対象外。遠隔情報は観測日を確認してください。"

    for index in range(_cities.item_count):
        if _cities.get_item_metadata(index) == _city:
            _cities.select(index)
            break
    var record := world.d3a_market_observation(_city)
    var rows: Dictionary = record.get("rows", {})
    _market.clear()
    if record.status == "known":
        var source: String = {"local": "現地", "visit": "訪問記録", "weekly": "遅延週報"}[record.source]
        _market_status.text = "%s / 観測 Day %d / 受信 Day %d / 経過 %d日" % [
            source, record.observed_day, record.received_day, record.age]
        var ids := rows.keys()
        ids.sort()
        for pid in ids:
            var item: Dictionary = rows[pid]
            var index := _market.add_item("%s  容量 %d/個  在庫 %.3f  購入 %.3fG  売却 %.3fG" % [
                world.get_product_name(pid), world.products[pid].size, item.qty, item.ask, item.bid])
            _market.set_item_metadata(index, pid)
            if local and pid == _pid:
                _market.select(index)
    else:
        _market_status.text = "初回週報の配信待ち" if record.status == "first_report_pending" else "遠隔相場は未取得"
    _cargo.clear()
    for pid in world.player.cargo:
        var label := "%s ×%d  容量 %d/個" % [
            world.get_product_name(pid), world.player.cargo[pid], world.products[pid].size]
        if not rows.has(pid) and record.status == "known":
            label += "（観測時点で市場未登録）"
        var index := _cargo.add_item(label)
        _cargo.set_item_metadata(index, pid)
    _map.set_focus_city(_city)
    var source_city: String = world.player.city
    var destination: String = world.player.dest if travelling else _city
    _map.set_selected_route([source_city, destination] if world.adj.get(source_city, []).has(destination) else [])
    _refreshing = false
    _refresh_quote()


func _refresh_quote() -> void:
    _quote = {}
    if _market_pane.visible and not _map_mode and not _pid.is_empty() and _city == world.player.city and not world.player.enroute:
        _quote = world.quote_player_trade("buy" if _direction.selected == 0 else "sell", _pid)
    _quantity.max_value = maxi(1, int(_quote.get("limit", 0)))
    _render_quote()


func _render_quote() -> void:
    _confirm.disabled = not _quote.get("ok", false) or _quote.get("limit", 0) < 1
    if _quote.is_empty():
        _quote_details.text = "現地の市場または所持品を選んでください"
    elif _confirm.disabled:
        _quote_details.text = str(_quote.get("error", _quote.get("reason", "")))
    else:
        var quantity := int(_quantity.value)
        var unit_size: int = world.products[_pid].size
        var selected_size := unit_size * quantity
        var change := -selected_size if _quote.direction == "sell" else selected_size
        var used_after := world._cargo_used(world.player) + change
        var total: float = _quote.unit_price * quantity
        var tax: float = total * _quote.tax_rate
        _quote_details.text = "%s / 上限 %d個 / 単価 %.3fG / 総額 %.3fG / 税 %.3fG / 差引 %.3fG" % [
            world.get_product_name(_pid), _quote.limit, _quote.unit_price, total, tax, total - tax]
        if not _quote.registered:
            _quote_details.text += "（未登録。売却が成立すると登録）"
        _quote_details.text += "\n容量 %d/個 / 選択 %d個で %d（%+d） / 取引後の積載 %d/%d" % [
            unit_size, quantity, selected_size, change, used_after, world.player.cap]
        if _quote.direction == "sell" and world._player_contracts != null:
            var affected := world._player_contracts.sale_shortfalls(world, _pid, quantity)
            if not affected.is_empty():
                _quote_details.text += "\n売却すると納品に使える貨物が不足します（契約 %s）" % ", ".join(affected)


func _trade() -> void:
    var result := world.d3a_trade(str(_quote.get("direction", "")), _pid, int(_quantity.value), _quote)
    _refresh_quote()
    _notice.text = "取引成立 / %d個 / 差引 %.3fG" % [result.qty, result.net] if result.ok else str(result.error)
