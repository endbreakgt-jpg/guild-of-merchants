extends Control

const MapView = preload("res://scripts/map_layer.gd")
var world: World
var session
var labels := {"free": "外販", "household": "生活", "business": "事業", "public": "公共"}
var _title := Label.new()
var _load_bar := ProgressBar.new()
var _notice := Label.new()
var _market_status := Label.new()
var _market := Tree.new()
var _cargo := ItemList.new()
var _cities := OptionButton.new()
var _neighbors := OptionButton.new()
var _quantity := SpinBox.new()
var _direction := TabBar.new()
var _quote_details := Label.new()
var _confirm := Button.new()
var _maximum := Button.new()
var _move := Button.new()
var _prepare := Button.new()
var _day := Button.new()
var _route := Label.new()
var _map_container := SubViewportContainer.new()
var _map := MapView.new()
var _quote := {}
var _move_quote := {}
var _pid := ""
var _city := ""
var _refreshing := false
var _busy := false
var _body := VBoxContainer.new()
var _guide := preload("res://scripts/mr4_guide.gd").new()
var _history := RichTextLabel.new()
var _totals := Label.new()
var _result := Label.new()
var _seen := 0
var _accent := Color("87dfd3")


func _row(parent: Control) -> HBoxContainer:
    var row := HBoxContainer.new()
    parent.add_child(row)
    row.add_theme_constant_override("separation", 14)
    return row


func _button(parent: Control, button: Button, title: String, action: Callable) -> void:
    button.text = title
    parent.add_child(button)
    button.pressed.connect(action)


func _ready() -> void:
    session = get_parent().market
    var reader := CsvLoader.new()
    for group in ["base", "processing"]:
        for row in reader.load_csv_dicts("res://data/economy_v1/" + group + "_types.csv"):
            labels[row.type_id] = row.name
    reader.free()
    theme = Theme.new()
    theme.default_font_size = 24
    var background := ColorRect.new()
    background.color = Color("15222f")
    add_child(background)
    background.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
    get_viewport().size_changed.connect(_resize)
    _resize()
    var scroll := ScrollContainer.new()
    add_child(scroll)
    scroll.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
    scroll.follow_focus = true
    var margin := MarginContainer.new()
    scroll.add_child(margin)
    margin.size_flags_horizontal = SIZE_EXPAND_FILL
    margin.size_flags_vertical = SIZE_EXPAND_FILL
    for edge in ["left", "right", "top", "bottom"]:
        margin.add_theme_constant_override("margin_" + edge, 20)
    margin.add_child(_body)
    _body.add_theme_constant_override("separation", 10)
    var top := _row(_body)
    _title.add_theme_font_size_override("font_size", 30)
    top.add_child(_title)
    top.add_child(_load_bar)
    _load_bar.size_flags_horizontal = SIZE_EXPAND_FILL
    _load_bar.size_flags_vertical = SIZE_SHRINK_CENTER
    _load_bar.custom_minimum_size = Vector2(140, 18)
    _load_bar.show_percentage = false
    _button(top, _day, "1日待機", _advance)
    _body.add_child(_guide)
    _guide.target_requested.connect(_target)
    _guide.toggle.pressed.connect(_highlight)
    _notice.text = "新規注文・増量は翌日更新　／　遠隔の相場は観測日の情報です"
    _notice.modulate = _accent
    _body.add_child(_notice)
    var center := _row(_body)
    center.size_flags_vertical = SIZE_EXPAND_FILL
    var left := VBoxContainer.new()
    var right := VBoxContainer.new()
    for pane in [left, right]:
        center.add_child(pane)
        pane.size_flags_horizontal = SIZE_EXPAND_FILL
        pane.add_theme_constant_override("separation", 8)
    left.size_flags_stretch_ratio = 1.35
    left.custom_minimum_size.x = 940
    right.custom_minimum_size.x = 760
    _build_market(left)
    _build_map(right)
    _build_ledger()
    _seen = session.revision
    if _seen > 0 or session.competing:
        _guide.step = 6
        _guide.display()
    if session.competing:
        _guide.toggle.hide()
        _guide.message.text = "利益型NPC 3人と競争中　／　毎朝、商人の行動後の注文残を表示します。遠隔情報は観測日時点です。"
    _city = world.player.city
    world.world_updated.connect(_published)
    world.player_arrived.connect(func(city):
        _city = city
        _map.begin_pick_for_player())
    _refresh()


func _resize() -> void:
    size = get_viewport_rect().size


func _build_market(left: Control) -> void:
    var bar := _row(left)
    bar.add_child(_direction)
    _direction.add_tab("  購入  ")
    _direction.add_tab("  売却  ")
    _direction.tab_changed.connect(func(_index):
        _pid = ""
        _refresh())
    _direction.size_flags_horizontal = SIZE_EXPAND_FILL
    bar.add_child(_cities)
    for city in world.cities:
        _cities.add_item("市場　" + world.get_city_name(city))
        _cities.set_item_metadata(_cities.item_count - 1, city)
    _cities.item_selected.connect(func(i): _select_city(_cities.get_item_metadata(i)))
    _button(bar, Button.new(), "現在地に戻る", _toggle_map)
    left.add_child(_market_status)
    left.add_child(_market)
    _market.columns = 4
    _market.hide_root = true
    _market.select_mode = Tree.SELECT_ROW
    _market.set_column_titles_visible(true)
    for i in 4:
        _market.set_column_title(i, ["商品", "用途", "公開残", "単価（G）"][i])
        _market.set_column_expand_ratio(i, [4, 4, 2, 3][i])
    _market.size_flags_vertical = SIZE_EXPAND_FILL
    _market.custom_minimum_size.y = 255
    _market.item_selected.connect(func():
        if not _refreshing:
            _select_product(_market.get_selected().get_metadata(0)))
    left.add_child(_quote_details)
    _quote_details.custom_minimum_size.y = 114
    _quote_details.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    var trade := _row(left)
    var label := Label.new()
    label.text = "数量"
    trade.add_child(label)
    _quantity.min_value = 1
    _quantity.custom_minimum_size.x = 170
    _quantity.value_changed.connect(func(_qty): _render_quote())
    trade.add_child(_quantity)
    _button(trade, _maximum, "最大", func(): _quantity.value = _quantity.max_value)
    _button(trade, _confirm, "購入を確定", _trade)
    _confirm.size_flags_horizontal = SIZE_EXPAND_FILL


func _build_map(right: Control) -> void:
    var bar := _row(right)
    bar.add_child(_neighbors)
    _neighbors.size_flags_horizontal = SIZE_EXPAND_FILL
    _neighbors.item_selected.connect(func(i):
        if i > 0:
            _select_city(_neighbors.get_item_metadata(i)))
    _button(bar, _prepare, "移動準備", _prepare_move)
    _button(bar, _move, "出発", _travel)
    right.add_child(_route)
    _route.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    _route.custom_minimum_size.y = 78
    right.add_child(_map_container)
    _map_container.size_flags_vertical = SIZE_EXPAND_FILL
    _map_container.stretch = true
    _map_container.custom_minimum_size.y = 260
    var viewport := SubViewport.new()
    _map_container.add_child(viewport)
    _map.world = world
    _map.base_map_path = "res://ui/back/WorldMap.png"
    _map.preview_path_on_hover = false
    _map.probe_enabled = false
    _map.pick_policy = 2
    viewport.add_child(_map)
    _map.city_picked.connect(_select_city)
    _map.begin_pick_for_player()
    _map_container.resized.connect(func():
        _map.set_viewport_override_size(Vector2i(_map_container.size))
        _focus_map())
    var label := Label.new()
    label.text = "所持品　／　選択して現地の買い手を探す"
    right.add_child(label)
    right.add_child(_cargo)
    _cargo.custom_minimum_size.y = 110
    _cargo.item_selected.connect(func(i): _select_product(_cargo.get_item_metadata(i)))


func _focus_map() -> void:
    var dest: String = world.player.dest if world.player.enroute else _city
    var path := []
    if dest in session.neighbors(world.player.city):
        path = [world.player.city, dest]
    _map.set_focus_city(dest)
    _map.set_selected_route(path)
    if not path.is_empty():
        _map.frame_route(path)


func _select_city(city: String) -> void:
    if _busy or world.player.enroute or not world.cities.has(city):
        return
    _city = city
    _pid = ""
    _refresh()


func _toggle_map() -> void:
    _select_city(world.player.city)


func _unhandled_key_input(event: InputEvent) -> void:
    if event.is_action_pressed("ui_cancel"):
        _toggle_map()
        get_viewport().set_input_as_handled()


func _target(step: int) -> void:
    if _busy or world.player.enroute:
        return
    if step == 2:
        _select_city("RE0002")
        return
    _toggle_map()
    _direction.current_tab = 0 if step == 1 else 1
    var key := _guide.BUY if step == 1 else _guide.SALE
    for item in _market.get_root().get_children():
        if item.get_metadata(0) == key:
            item.select(0)
            _market.scroll_to_item(item)
            _quantity.value = 2 if step == 1 else _guide.bought - _guide.sold
            return
    _quote_details.text = "対象の注文がありません。自由交易を続けられます。"


func _published() -> void:
    if session.revision > _seen:
        _seen = session.revision
        if not session.competing:
            _guide.observe(session.log_rows.back(), world.player)
    # The session remains busy throughout world_updated. Quote after it unlocks.
    if not _busy:
        _refresh.call_deferred()


func _refresh() -> void:
    _refreshing = true
    _move_quote = {}
    var travelling: bool = world.player.enroute
    var local: bool = not travelling and _city == world.player.city
    if not session.areas.is_empty():
        var names := PackedStringArray()
        var incoming := PackedStringArray()
        for id in session.areas:
            var distance: int = session.areas[id].get(_city, 4)
            if distance <= 3:
                names.append(id + ("外" if distance == 3 else "内"))
        for r in session.core._purpose_book.reservations.values():
            if r.city == _city and (session.background == null or not session.background.cargo.has(str(r.id))):
                incoming.append("%s×%d %s" % [world.get_product_name(r.pid), r.remaining, "到着日未定" if r.eta == null else "Day%d" % r.eta])
        _guide.message.text = "利益3人・物流6人と競争中　商圏 %s　確定入荷 %d件（詳細はカーソル）" % [" ".join(names), incoming.size()]
        if session.background != null:
            _guide.message.text = "基礎物流 " + session.background.coefficient() + "　" + _guide.message.text.replace("確定入荷", "委託入荷")
        _guide.message.mouse_filter = Control.MOUSE_FILTER_STOP
        _guide.message.tooltip_text = "内＝中心、外＝外縁　初回ガイドは競争offのみ。\n" + "\n".join(incoming)
    if session.core._ale_trial:
        var active: bool = session.core._household.ale_factor > 1
        _guide.message.text = ("[開発 ale_v1 有効] " if active else "[開発 ale_v1 通常] ") + _guide.message.text
    if not session.closed_edges.is_empty():
        _guide.message.text = "RT01 本日通行不可　" + _guide.message.text
    _day.disabled = not session.stopped.is_empty()
    _day.text = "移動を1日進める" if travelling else "1日待機"
    _map.set_map_input_enabled(not travelling and not _busy)
    _move.disabled = true
    _cities.disabled = travelling
    _neighbors.disabled = travelling
    _neighbors.clear()
    _neighbors.add_item("隣接する移動先")
    _neighbors.set_item_disabled(0, true)
    _neighbors.selected = 0
    for dest in session.neighbors(world.player.city):
        var cost: Dictionary = session.move_quote(dest)
        if not cost.is_empty():
            _neighbors.add_item("%s　%d日" % [world.get_city_name(dest), cost.days])
            _neighbors.set_item_metadata(_neighbors.item_count - 1, dest)
            if dest == _city:
                _neighbors.select(_neighbors.item_count - 1)
    _prepare.disabled = _neighbors.selected <= 0 or travelling or _day.disabled
    _route.text = "MAPか隣接一覧から移動先を選択してください"
    if travelling:
        _route.text = "%sへ移動中　残り%d日　到着 Day %d" % [
            world.get_city_name(world.player.dest), world.player.arrival_day - world.day, world.player.arrival_day]
    elif not local:
        _route.text = world.get_city_name(_city) + ("　移動準備で費用を確認" if not _prepare.disabled else "　隣接陸路なし")
    _focus_map()
    _title.text = "MR-4 試遊（保存不可）　Day %d　%s　現金 %.2fG　積載 %d / %d" % [
        world.day, world.get_city_name(world.player.city), world.player.cash, session.used(), world.player.cap]
    _load_bar.max_value = world.player.cap
    _load_bar.value = session.used()
    if _day.disabled:
        _notice.text = "停止 " + session.stopped
    for i in range(_cities.item_count):
        if _cities.get_item_metadata(i) == _city:
            _cities.select(i)
    _cargo.clear()
    var unsold := 0.0
    for p in world.player.cargo:
        var count: int = world.player.cargo[p]
        var cost: float = get_parent().ledger.cost(session.lots[p])
        unsold += cost
        var index := _cargo.add_item("%s ×%d　容量%d　FIFO原価 %.3fG" % [
            world.get_product_name(p), count, count * world.products[p].size, cost])
        _cargo.set_item_metadata(index, p)
    _show_ledger(unsold)
    _market.clear()
    var root := _market.create_item()
    var record: Dictionary = session.intel.market(world, _city)
    _market_status.text = {"unobserved": "未観測", "first_report_pending": "初報未着",
        "expired": "期限切れ"}.get(record.status, "")
    if record.has("age"):
        _market_status.text += "%s　観測日%d / 受信日%d（%d日前）" % [
            {"local": "現地", "visit": "訪問", "weekly": "週報"}.get(record.get("source", ""), ""),
            record.observed_day, record.received_day, record.age]
    for key in record.get("rows", {}):
        var r: Dictionary = record.rows[key]
        if (r.side == "sell") != (_direction.current_tab == 0):
            continue
        var purpose: String = labels.get(r.purpose, "産業 " + str(labels.get(r.purpose.get_slice(":", 2), r.purpose)))
        var item := _market.create_item(root)
        item.set_metadata(0, key)
        item.set_text(0, world.get_product_name(r.pid))
        item.set_text(1, purpose)
        item.set_text(2, str(r.qty))
        item.set_text(3, "%.3f" % r.price)
        for i in 4:
            item.set_tooltip_text(i, "#%d　参考 %.3fG%s" % [r.id, r.reference, "" if r.registered else " 未登録"])
            if r.has("issued"):
                item.set_tooltip_text(i, item.get_tooltip_text(i) + "　発行 Day%d" % r.issued)
            if i >= 2:
                item.set_text_alignment(i, HORIZONTAL_ALIGNMENT_RIGHT)
        if key == _pid and local:
            item.select(0)
    if root.get_child_count() == 0 and record.status == "known":
        _market_status.text += "　該当注文なし"
    if _market.get_selected() == null:
        _pid = ""
    else:
        _market.scroll_to_item(_market.get_selected())
    _refreshing = false
    _render_quote()
    _highlight()


func _highlight() -> void:
    var gold := Color("ffda91")
    var step: int = _guide.step
    _day.modulate = gold if step == 3 else Color.WHITE
    _prepare.modulate = gold if step == 2 and _city == "RE0002" and _move.disabled else Color.WHITE
    _move.modulate = gold if step == 2 and _city == "RE0002" and not _move.disabled else Color.WHITE
    for item in _market.get_root().get_children():
        var key: String = item.get_metadata(0)
        var recommended := (step == 1 and key == _guide.BUY) or (step == 4 and key == _guide.SALE)
        item.set_custom_color(0, gold if recommended else Color.WHITE)


func _select_product(key: String) -> void:
    if _refreshing or _busy or world.player.enroute:
        return
    if world.products.has(key):
        _city = world.player.city
        _direction.current_tab = 1
        _pid = ""
        _refresh()
        for item in _market.get_root().get_children():
            if item.get_metadata(0).get_slice("/", 2) == key:
                item.select(0)
                _market.scroll_to_item(item)
                return
        _quote_details.text = "この商品の買い手はいません"
        return
    if _city != world.player.city:
        return
    _pid = key
    _refreshing = true
    _quantity.value = 1
    _refreshing = false
    _render_quote()


func _render_quote() -> void:
    if _refreshing:
        return
    var buying := _direction.current_tab == 0
    _confirm.text = "購入を確定" if buying else "売却を確定"
    _confirm.disabled = true
    _maximum.disabled = true
    _quantity.editable = false
    _quote = {}
    _quote_details.tooltip_text = ""
    _quote_details.text = "注文を選択してください"
    if world.player.enroute or _city != world.player.city:
        _quote_details.text = "現地でのみ取引できます"
        return
    if _pid.is_empty():
        return
    var first: Dictionary = session.quote(_pid, 1)
    if first.is_empty() or (first.side == "sell") != buying:
        _quote_details.text = "見積不可　注文を再選択してください"
        return
    _refreshing = true
    _quantity.max_value = maxi(1, first.limit)
    _refreshing = false
    _quote = session.quote(_pid, int(_quantity.value))
    var q := _quote
    var after: int = q.used + (1 if buying else -1) * q.size * q.quantity
    _quote_details.text = "%s × %d　上限 %d個　単価 %.3fG　総額 %.3fG\n容量 %d/個　合計 %d　売買後 %d / %d　税 %.3fG　%s %.3fG" % [
        world.get_product_name(q.pid), q.quantity, q.limit, q.price, q.gross, q.size,
        q.size * q.quantity, after, q.cap, q.tax, "支払" if buying else "手取", q.gross - q.tax]
    _quote_details.tooltip_text = "#%d　参考 %.3fG" % [q.id, session.core._regional_reference[q.city][q.pid]]
    if buying:
        var stock := world.get_market_external_stock(q.city, q.pid)
        _quote_details.tooltip_text += "　地元保護 %.3f　外販上限 %d" % [
            stock.protected + stock.extra_protection, stock.purchase_limit]
    if q.limit < 1:
        var reason := "貨物不足"
        if q.balance < q.price:
            reason = "支払資金不足"
        elif buying:
            reason = "容量不足" if after > q.cap else "外販可能在庫なし"
        _quote_details.text += "\n取引不可　" + reason
        return
    _quantity.editable = true
    _maximum.disabled = false
    _confirm.disabled = false


func _prepare_move() -> void:
    if _busy:
        return
    _move_quote = session.move_quote(_city)
    _move.disabled = true
    if _move_quote.is_empty():
        _route.text = "隣接する陸路の都市を選択してください"
        return
    var f := _move_quote
    _route.text = "%sまで%d日\n旅費 %.3fG ＋ 通行税 %.3fG ＋ 道路料 %.3fG ＝ %.3fG" % [
        world.get_city_name(_city), f.days, f.travel, f.tax, f.toll, f.total]
    _move.disabled = f.total > world.player.cash
    _highlight()
    if _move.disabled:
        _route.text += "　資金不足"


func _travel() -> void:
    if not _move.disabled:
        _execute("depart", _move_quote)


func _trade() -> void:
    if not _confirm.disabled:
        _execute("trade", _quote)


func _advance() -> void:
    if not _day.disabled:
        _execute("day", {})


func _input(_event: InputEvent) -> void:
    if _busy:
        get_viewport().set_input_as_handled()


func _execute(action: String, q: Dictionary) -> void:
    if _busy:
        return
    _busy = true
    _map.set_map_input_enabled(false)
    _notice.text = "処理中…"
    await get_tree().process_frame
    await get_tree().process_frame
    match action:
        "trade":
            if session.trade(q):
                _notice.text = "%s ×%d　%s %.3fG" % [world.get_product_name(q.pid), q.quantity,
                    "支払" if q.side == "sell" else "手取", q.gross - q.tax]
            else:
                _notice.text = "取引不可　条件を再確認してください"
        "depart":
            _notice.text = "出発しました" if session.depart(q) else "出発条件を再確認してください"
        "day":
            var report: Dictionary = session.advance()
            _notice.text = "Day %d　日次更新完了" % world.day if not report.is_empty() else "日次処理停止"
    # Drain input queued during synchronous settlement before enabling controls.
    await get_tree().process_frame
    _busy = false
    _refresh()


func _build_ledger() -> void:
    _body.add_child(HSeparator.new())
    var row := _row(_body)
    var log_box := VBoxContainer.new()
    row.add_child(log_box)
    log_box.size_flags_horizontal = SIZE_EXPAND_FILL
    var title := Label.new()
    title.text = "行動ログ　／　直近200件"
    title.modulate = _accent
    log_box.add_child(title)
    log_box.add_child(_history)
    _history.size_flags_vertical = SIZE_EXPAND_FILL
    _history.selection_enabled = true
    _history.scroll_following = true
    _history.add_theme_font_size_override("normal_font_size", 22)
    var summary := VBoxContainer.new()
    row.add_child(summary)
    summary.custom_minimum_size.x = 790
    summary.add_child(_result)
    _result.add_theme_font_size_override("font_size", 28)
    summary.add_child(_totals)
    _totals.add_theme_font_size_override("font_size", 22)


func _show_ledger(unsold: float) -> void:
    var ledger = get_parent().ledger
    var history := "\n".join(ledger.lines)
    if history != _history.text:
        _history.text = history
        _history.scroll_to_line(maxi(0, ledger.lines.size() - 1))
    _result.modulate = _accent if ledger.profit() >= 0 else Color("ffad98")
    _result.text = "実現損益　%+.3f G　　 現金増減　%+.3f G" % [
        ledger.profit(), world.player.cash - 500.0]
    _totals.text = "累計仕入 %.3f G　 未売原価 %.3f G\n卸総額 %.3f　税 %.3f　手取 %.3f G\n売却済原価 %.3f G　 移動実費 %.3f G" % [
        ledger.purchases, unsold, ledger.gross, ledger.tax, ledger.gross - ledger.tax, ledger.sold_cost, ledger.travel]
