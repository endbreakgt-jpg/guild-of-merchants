extends Control

const MapView = [world.get_product_name(r.pid), r.remaining, r.eta]reload("res://scripts/map_layer.gd")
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
var _guide := [world.get_product_name(r.pid), r.remaining, r.eta]reload("res://scripts/mr4_guide.gd").new()
var _history := RichTextLabel.new()
var _totals := Label.new()
var _result := Label.new()
var _seen := 0
var _accent := Color("87dfd3")


func _row(parent: Control) -> HBoxContainer:
 [world.get_product_name(r.pid), r.remaining, r.eta]  var row := HBoxContainer.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  parent.add_child(row)
 [world.get_product_name(r.pid), r.remaining, r.eta]  row.add_theme_constant_override("separation", 14)
 [world.get_product_name(r.pid), r.remaining, r.eta]  return row


func _button(parent: Control, button: Button, [world.get_product_name(r.pid), r.remaining, r.eta]itle: String, action: Callable) -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  button.text = title
 [world.get_product_name(r.pid), r.remaining, r.eta]  parent.add_child(button)
 [world.get_product_name(r.pid), r.remaining, r.eta]  button.pressed.connect(action)


func _ready() -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  session = get_parent().market
 [world.get_product_name(r.pid), r.remaining, r.eta]  var reader := CsvLoader.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  for group in ["base", "processing"]:
 [world.get_product_name(r.pid), r.remaining, r.eta]      for row in reader.load_csv_dicts("res://data/economy_v1/" + group + "_types.csv"):
 [world.get_product_name(r.pid), r.remaining, r.eta]          labels[row.type_id] = row.name
 [world.get_product_name(r.pid), r.remaining, r.eta]  reader.free()
 [world.get_product_name(r.pid), r.remaining, r.eta]  theme = Theme.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  theme.default_font_size = 24
 [world.get_product_name(r.pid), r.remaining, r.eta]  var background := ColorRect.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  background.color = Color("15222f")
 [world.get_product_name(r.pid), r.remaining, r.eta]  add_child(background)
 [world.get_product_name(r.pid), r.remaining, r.eta]  background.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
 [world.get_product_name(r.pid), r.remaining, r.eta]  get_viewport().size_changed.connect(_resize)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _resize()
 [world.get_product_name(r.pid), r.remaining, r.eta]  var scroll := ScrollContainer.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  add_child(scroll)
 [world.get_product_name(r.pid), r.remaining, r.eta]  scroll.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
 [world.get_product_name(r.pid), r.remaining, r.eta]  scroll.follow_focus = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  var margin := MarginContainer.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  scroll.add_child(margin)
 [world.get_product_name(r.pid), r.remaining, r.eta]  margin.size_flags_horizontal = SIZE_EXPAND_FILL
 [world.get_product_name(r.pid), r.remaining, r.eta]  margin.size_flags_vertical = SIZE_EXPAND_FILL
 [world.get_product_name(r.pid), r.remaining, r.eta]  for edge in ["left", "right", "top", "bottom"]:
 [world.get_product_name(r.pid), r.remaining, r.eta]      margin.add_theme_constant_override("margin_" + edge, 20)
 [world.get_product_name(r.pid), r.remaining, r.eta]  margin.add_child(_body)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _body.add_theme_constant_override("separation", 10)
 [world.get_product_name(r.pid), r.remaining, r.eta]  var top := _row(_body)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _title.add_theme_font_size_override("font_size", 30)
 [world.get_product_name(r.pid), r.remaining, r.eta]  top.add_child(_title)
 [world.get_product_name(r.pid), r.remaining, r.eta]  top.add_child(_load_bar)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _load_bar.size_flags_horizontal = SIZE_EXPAND_FILL
 [world.get_product_name(r.pid), r.remaining, r.eta]  _load_bar.size_flags_vertical = SIZE_SHRINK_CENTER
 [world.get_product_name(r.pid), r.remaining, r.eta]  _load_bar.custom_minimum_size = Vector2(140, 18)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _load_bar.show_percentage = false
 [world.get_product_name(r.pid), r.remaining, r.eta]  _button(top, _day, "1日待機", _advance)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _body.add_child(_guide)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _guide.target_requested.connect(_target)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _guide.toggle.pressed.connect(_highlight)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _notice.text = "新規注文・増量は翌日更新　／　遠隔の相場は観測日の情報です"
 [world.get_product_name(r.pid), r.remaining, r.eta]  _notice.modulate = _accent
 [world.get_product_name(r.pid), r.remaining, r.eta]  _body.add_child(_notice)
 [world.get_product_name(r.pid), r.remaining, r.eta]  var center := _row(_body)
 [world.get_product_name(r.pid), r.remaining, r.eta]  center.size_flags_vertical = SIZE_EXPAND_FILL
 [world.get_product_name(r.pid), r.remaining, r.eta]  var left := VBoxContainer.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  var right := VBoxContainer.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  for pane in [left, right]:
 [world.get_product_name(r.pid), r.remaining, r.eta]      center.add_child(pane)
 [world.get_product_name(r.pid), r.remaining, r.eta]      pane.size_flags_horizontal = SIZE_EXPAND_FILL
 [world.get_product_name(r.pid), r.remaining, r.eta]      pane.add_theme_constant_override("separation", 8)
 [world.get_product_name(r.pid), r.remaining, r.eta]  left.size_flags_stretch_ratio = 1.35
 [world.get_product_name(r.pid), r.remaining, r.eta]  left.custom_minimum_size.x = 940
 [world.get_product_name(r.pid), r.remaining, r.eta]  right.custom_minimum_size.x = 760
 [world.get_product_name(r.pid), r.remaining, r.eta]  _build_market(left)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _build_map(right)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _build_ledger()
 [world.get_product_name(r.pid), r.remaining, r.eta]  _seen = session.revision
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _seen > 0 or session.competing:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _guide.step = 6
 [world.get_product_name(r.pid), r.remaining, r.eta]      _guide.display()
 [world.get_product_name(r.pid), r.remaining, r.eta]  if session.competing:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _guide.toggle.hide()
 [world.get_product_name(r.pid), r.remaining, r.eta]      _guide.message.text = "利益型NPC 3人と競争中　／　毎朝、商人の行動後の注文残を表示します。遠隔情報は観測日時点です。"
 [world.get_product_name(r.pid), r.remaining, r.eta]  _city = world.player.city
 [world.get_product_name(r.pid), r.remaining, r.eta]  world.world_updated.connect(_published)
 [world.get_product_name(r.pid), r.remaining, r.eta]  world.player_arrived.connect(func(city):
 [world.get_product_name(r.pid), r.remaining, r.eta]      _city = city
 [world.get_product_name(r.pid), r.remaining, r.eta]      _map.begin_pick_for_player())
 [world.get_product_name(r.pid), r.remaining, r.eta]  _refresh()


func _resize() -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  size = get_viewport_rect().size


func _build_market(left: Control) -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  var bar := _row(left)
 [world.get_product_name(r.pid), r.remaining, r.eta]  bar.add_child(_direction)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _direction.add_tab("  購入  ")
 [world.get_product_name(r.pid), r.remaining, r.eta]  _direction.add_tab("  売却  ")
 [world.get_product_name(r.pid), r.remaining, r.eta]  _direction.tab_changed.connect(func(_index):
 [world.get_product_name(r.pid), r.remaining, r.eta]      _pid = ""
 [world.get_product_name(r.pid), r.remaining, r.eta]      _refresh())
 [world.get_product_name(r.pid), r.remaining, r.eta]  _direction.size_flags_horizontal = SIZE_EXPAND_FILL
 [world.get_product_name(r.pid), r.remaining, r.eta]  bar.add_child(_cities)
 [world.get_product_name(r.pid), r.remaining, r.eta]  for city in world.cities:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _cities.add_item("市場　" + world.get_city_name(city))
 [world.get_product_name(r.pid), r.remaining, r.eta]      _cities.set_item_metadata(_cities.item_count - 1, city)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _cities.item_selected.connect(func(i): _select_city(_cities.get_item_metadata(i)))
 [world.get_product_name(r.pid), r.remaining, r.eta]  _button(bar, Button.new(), "現在地に戻る", _toggle_map)
 [world.get_product_name(r.pid), r.remaining, r.eta]  left.add_child(_market_status)
 [world.get_product_name(r.pid), r.remaining, r.eta]  left.add_child(_market)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _market.columns = 4
 [world.get_product_name(r.pid), r.remaining, r.eta]  _market.hide_root = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  _market.select_mode = Tree.SELECT_ROW
 [world.get_product_name(r.pid), r.remaining, r.eta]  _market.set_column_titles_visible(true)
 [world.get_product_name(r.pid), r.remaining, r.eta]  for i in 4:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _market.set_column_title(i, ["商品", "用途", "公開残", "単価（G）"][i])
 [world.get_product_name(r.pid), r.remaining, r.eta]      _market.set_column_expand_ratio(i, [4, 4, 2, 3][i])
 [world.get_product_name(r.pid), r.remaining, r.eta]  _market.size_flags_vertical = SIZE_EXPAND_FILL
 [world.get_product_name(r.pid), r.remaining, r.eta]  _market.custom_minimum_size.y = 255
 [world.get_product_name(r.pid), r.remaining, r.eta]  _market.item_selected.connect(func():
 [world.get_product_name(r.pid), r.remaining, r.eta]      if not _refreshing:
 [world.get_product_name(r.pid), r.remaining, r.eta]          _select_product(_market.get_selected().get_metadata(0)))
 [world.get_product_name(r.pid), r.remaining, r.eta]  left.add_child(_quote_details)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quote_details.custom_minimum_size.y = 114
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quote_details.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
 [world.get_product_name(r.pid), r.remaining, r.eta]  var trade := _row(left)
 [world.get_product_name(r.pid), r.remaining, r.eta]  var label := Label.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  label.text = "数量"
 [world.get_product_name(r.pid), r.remaining, r.eta]  trade.add_child(label)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quantity.min_value = 1
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quantity.custom_minimum_size.x = 170
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quantity.value_changed.connect(func(_qty): _render_quote())
 [world.get_product_name(r.pid), r.remaining, r.eta]  trade.add_child(_quantity)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _button(trade, _maximum, "最大", func(): _quantity.value = _quantity.max_value)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _button(trade, _confirm, "購入を確定", _trade)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _confirm.size_flags_horizontal = SIZE_EXPAND_FILL


func _build_map(right: Control) -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  var bar := _row(right)
 [world.get_product_name(r.pid), r.remaining, r.eta]  bar.add_child(_neighbors)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _neighbors.size_flags_horizontal = SIZE_EXPAND_FILL
 [world.get_product_name(r.pid), r.remaining, r.eta]  _neighbors.item_selected.connect(func(i):
 [world.get_product_name(r.pid), r.remaining, r.eta]      if i > 0:
 [world.get_product_name(r.pid), r.remaining, r.eta]          _select_city(_neighbors.get_item_metadata(i)))
 [world.get_product_name(r.pid), r.remaining, r.eta]  _button(bar, _prepare, "移動準備", _prepare_move)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _button(bar, _move, "出発", _travel)
 [world.get_product_name(r.pid), r.remaining, r.eta]  right.add_child(_route)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _route.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
 [world.get_product_name(r.pid), r.remaining, r.eta]  _route.custom_minimum_size.y = 78
 [world.get_product_name(r.pid), r.remaining, r.eta]  right.add_child(_map_container)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map_container.size_flags_vertical = SIZE_EXPAND_FILL
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map_container.stretch = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map_container.custom_minimum_size.y = 260
 [world.get_product_name(r.pid), r.remaining, r.eta]  var viewport := SubViewport.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map_container.add_child(viewport)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map.world = world
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map.base_map_path = "res://ui/back/WorldMap.png"
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map.preview_path_on_hover = false
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map.probe_enabled = false
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map.pick_policy = 2
 [world.get_product_name(r.pid), r.remaining, r.eta]  viewport.add_child(_map)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map.city_picked.connect(_select_city)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map.begin_pick_for_player()
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map_container.resized.connect(func():
 [world.get_product_name(r.pid), r.remaining, r.eta]      _map.set_viewport_override_size(Vector2i(_map_container.size))
 [world.get_product_name(r.pid), r.remaining, r.eta]      _focus_map())
 [world.get_product_name(r.pid), r.remaining, r.eta]  var label := Label.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  label.text = "所持品　／　選択して現地の買い手を探す"
 [world.get_product_name(r.pid), r.remaining, r.eta]  right.add_child(label)
 [world.get_product_name(r.pid), r.remaining, r.eta]  right.add_child(_cargo)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _cargo.custom_minimum_size.y = 110
 [world.get_product_name(r.pid), r.remaining, r.eta]  _cargo.item_selected.connect(func(i): _select_product(_cargo.get_item_metadata(i)))


func _focus_map() -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  var dest: String = world.player.dest if world.player.enroute else _city
 [world.get_product_name(r.pid), r.remaining, r.eta]  var path := []
 [world.get_product_name(r.pid), r.remaining, r.eta]  if dest in world.adj.get(world.player.city, []):
 [world.get_product_name(r.pid), r.remaining, r.eta]      path = [world.player.city, dest]
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map.set_focus_city(dest)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map.set_selected_route(path)
 [world.get_product_name(r.pid), r.remaining, r.eta]  if not path.is_empty():
 [world.get_product_name(r.pid), r.remaining, r.eta]      _map.frame_route(path)


func _select_city(city: String) -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _busy or world.player.enroute or not world.cities.has(city):
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  _city = city
 [world.get_product_name(r.pid), r.remaining, r.eta]  _pid = ""
 [world.get_product_name(r.pid), r.remaining, r.eta]  _refresh()


func _toggle_map() -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  _select_city(world.player.city)


func _unhandled_key_input(event: InputEvent) -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  if event.is_action_pressed("ui_cancel"):
 [world.get_product_name(r.pid), r.remaining, r.eta]      _toggle_map()
 [world.get_product_name(r.pid), r.remaining, r.eta]      get_viewport().set_input_as_handled()


func _target(step: [world.get_product_name(r.pid), r.remaining, r.eta]nt) -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _busy or world.player.enroute:
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  if step == 2:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _select_city("RE0002")
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  _toggle_map()
 [world.get_product_name(r.pid), r.remaining, r.eta]  _direction.current_tab = 0 if step == 1 else 1
 [world.get_product_name(r.pid), r.remaining, r.eta]  var key := _guide.BUY if step == 1 else _guide.SALE
 [world.get_product_name(r.pid), r.remaining, r.eta]  for item in _market.get_root().get_children():
 [world.get_product_name(r.pid), r.remaining, r.eta]      if item.get_metadata(0) == key:
 [world.get_product_name(r.pid), r.remaining, r.eta]          item.select(0)
 [world.get_product_name(r.pid), r.remaining, r.eta]          _market.scroll_to_item(item)
 [world.get_product_name(r.pid), r.remaining, r.eta]          _quantity.value = 2 if step == 1 else _guide.bought - _guide.sold
 [world.get_product_name(r.pid), r.remaining, r.eta]          return
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quote_details.text = "対象の注文がありません。自由交易を続けられます。"


func _published() -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  if session.revision > _seen:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _seen = session.revision
 [world.get_product_name(r.pid), r.remaining, r.eta]      if not session.competing:
 [world.get_product_name(r.pid), r.remaining, r.eta]          _guide.observe(session.log_rows.back(), world.player)
 [world.get_product_name(r.pid), r.remaining, r.eta]  # The session remains busy throughout world_updated. Quote after it unlocks.
 [world.get_product_name(r.pid), r.remaining, r.eta]  if not _busy:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _refresh.call_deferred()


func _refresh() -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  _refreshing = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  _move_quote = {}
 [world.get_product_name(r.pid), r.remaining, r.eta]  var travelling: bool = world.player.enroute
 [world.get_product_name(r.pid), r.remaining, r.eta]  var local: bool = not travelling and _city == world.player.city
 [world.get_product_name(r.pid), r.remaining, r.eta]  if not session.areas.is_empty():
 [world.get_product_name(r.pid), r.remaining, r.eta]      var names := PackedStringArray()
 [world.get_product_name(r.pid), r.remaining, r.eta]      var incoming := PackedStringArray()
 [world.get_product_name(r.pid), r.remaining, r.eta]      for id in session.areas:
 [world.get_product_name(r.pid), r.remaining, r.eta]          var distance: int = session.areas[id].get(_city, 4)
 [world.get_product_name(r.pid), r.remaining, r.eta]          if distance <= 3:
 [world.get_product_name(r.pid), r.remaining, r.eta]              names.append(id + ("外" if distance == 3 else "内"))
 [world.get_product_name(r.pid), r.remaining, r.eta]      for r in session.core._purpose_book.reservations.values():
 [world.get_product_name(r.pid), r.remaining, r.eta]          if r.city == _city:
 [world.get_product_name(r.pid), r.remaining, r.eta]              incoming.append("%s×%d Day%d" % [r.pid, r.remaining, r.eta])
 [world.get_product_name(r.pid), r.remaining, r.eta]      _guide.message.text = "利益3人・物流6人と競争中　商圏 %s　確定入荷 %d件（詳細はカーソル）" % [" ".join(names), incoming.size()]
 [world.get_product_name(r.pid), r.remaining, r.eta]      _guide.message.mouse_filter = Control.MOUSE_FILTER_STOP
 [world.get_product_name(r.pid), r.remaining, r.eta]      _guide.message.tooltip_text = "内＝中心、外＝外縁　初回ガイドは競争offのみ。\n" + "\n".join(incoming)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _day.disabled = not session.stopped.is_empty()
 [world.get_product_name(r.pid), r.remaining, r.eta]  _day.text = "移動を1日進める" if travelling else "1日待機"
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map.set_map_input_enabled(not travelling and not _busy)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _move.disabled = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  _cities.disabled = travelling
 [world.get_product_name(r.pid), r.remaining, r.eta]  _neighbors.disabled = travelling
 [world.get_product_name(r.pid), r.remaining, r.eta]  _neighbors.clear()
 [world.get_product_name(r.pid), r.remaining, r.eta]  _neighbors.add_item("隣接する移動先")
 [world.get_product_name(r.pid), r.remaining, r.eta]  _neighbors.set_item_disabled(0, true)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _neighbors.selected = 0
 [world.get_product_name(r.pid), r.remaining, r.eta]  for dest in world.adj.get(world.player.city, []):
 [world.get_product_name(r.pid), r.remaining, r.eta]      var cost: Dictionary = session.move_quote(dest)
 [world.get_product_name(r.pid), r.remaining, r.eta]      if not cost.is_empty():
 [world.get_product_name(r.pid), r.remaining, r.eta]          _neighbors.add_item("%s　%d日" % [world.get_city_name(dest), cost.days])
 [world.get_product_name(r.pid), r.remaining, r.eta]          _neighbors.set_item_metadata(_neighbors.item_count - 1, dest)
 [world.get_product_name(r.pid), r.remaining, r.eta]          if dest == _city:
 [world.get_product_name(r.pid), r.remaining, r.eta]              _neighbors.select(_neighbors.item_count - 1)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _prepare.disabled = _neighbors.selected <= 0 or travelling or _day.disabled
 [world.get_product_name(r.pid), r.remaining, r.eta]  _route.text = "MAPか隣接一覧から移動先を選択してください"
 [world.get_product_name(r.pid), r.remaining, r.eta]  if travelling:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _route.text = "%sへ移動中　残り%d日　到着 Day %d" % [
 [world.get_product_name(r.pid), r.remaining, r.eta]          world.get_city_name(world.player.dest), world.player.arrival_day - world.day, world.player.arrival_day]
 [world.get_product_name(r.pid), r.remaining, r.eta]  elif not local:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _route.text = world.get_city_name(_city) + ("　移動準備で費用を確認" if not _prepare.disabled else "　隣接陸路なし")
 [world.get_product_name(r.pid), r.remaining, r.eta]  _focus_map()
 [world.get_product_name(r.pid), r.remaining, r.eta]  _title.text = "MR-4 試遊（保存不可）　Day %d　%s　現金 %.2fG　積載 %d / %d" % [
 [world.get_product_name(r.pid), r.remaining, r.eta]      world.day, world.get_city_name(world.player.city), world.player.cash, session.used(), world.player.cap]
 [world.get_product_name(r.pid), r.remaining, r.eta]  _load_bar.max_value = world.player.cap
 [world.get_product_name(r.pid), r.remaining, r.eta]  _load_bar.value = session.used()
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _day.disabled:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _notice.text = "停止 " + session.stopped
 [world.get_product_name(r.pid), r.remaining, r.eta]  for i in range(_cities.item_count):
 [world.get_product_name(r.pid), r.remaining, r.eta]      if _cities.get_item_metadata(i) == _city:
 [world.get_product_name(r.pid), r.remaining, r.eta]          _cities.select(i)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _cargo.clear()
 [world.get_product_name(r.pid), r.remaining, r.eta]  var unsold := 0.0
 [world.get_product_name(r.pid), r.remaining, r.eta]  for p in world.player.cargo:
 [world.get_product_name(r.pid), r.remaining, r.eta]      var count: int = world.player.cargo[p]
 [world.get_product_name(r.pid), r.remaining, r.eta]      var cost: float = get_parent().ledger.cost(session.lots[p])
 [world.get_product_name(r.pid), r.remaining, r.eta]      unsold += cost
 [world.get_product_name(r.pid), r.remaining, r.eta]      var index := _cargo.add_item("%s ×%d　容量%d　FIFO原価 %.3fG" % [
 [world.get_product_name(r.pid), r.remaining, r.eta]          world.get_product_name(p), count, count * world.products[p].size, cost])
 [world.get_product_name(r.pid), r.remaining, r.eta]      _cargo.set_item_metadata(index, p)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _show_ledger(unsold)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _market.clear()
 [world.get_product_name(r.pid), r.remaining, r.eta]  var root := _market.create_item()
 [world.get_product_name(r.pid), r.remaining, r.eta]  var record: Dictionary = session.intel.market(world, _city)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _market_status.text = {"unobserved": "未観測", "first_report_pending": "初報未着",
 [world.get_product_name(r.pid), r.remaining, r.eta]      "expired": "期限切れ"}.get(record.status, "")
 [world.get_product_name(r.pid), r.remaining, r.eta]  if record.has("age"):
 [world.get_product_name(r.pid), r.remaining, r.eta]      _market_status.text += "%s　観測日%d / 受信日%d（%d日前）" % [
 [world.get_product_name(r.pid), r.remaining, r.eta]          {"local": "現地", "visit": "訪問", "weekly": "週報"}.get(record.get("source", ""), ""),
 [world.get_product_name(r.pid), r.remaining, r.eta]          record.observed_day, record.received_day, record.age]
 [world.get_product_name(r.pid), r.remaining, r.eta]  for key in record.get("rows", {}):
 [world.get_product_name(r.pid), r.remaining, r.eta]      var r: Dictionary = record.rows[key]
 [world.get_product_name(r.pid), r.remaining, r.eta]      if (r.side == "sell") != (_direction.current_tab == 0):
 [world.get_product_name(r.pid), r.remaining, r.eta]          continue
 [world.get_product_name(r.pid), r.remaining, r.eta]      var purpose: String = labels.get(r.purpose, "産業 " + str(labels.get(r.purpose.get_slice(":", 2), r.purpose)))
 [world.get_product_name(r.pid), r.remaining, r.eta]      var item := _market.create_item(root)
 [world.get_product_name(r.pid), r.remaining, r.eta]      item.set_metadata(0, key)
 [world.get_product_name(r.pid), r.remaining, r.eta]      item.set_text(0, world.get_product_name(r.pid))
 [world.get_product_name(r.pid), r.remaining, r.eta]      item.set_text(1, purpose)
 [world.get_product_name(r.pid), r.remaining, r.eta]      item.set_text(2, str(r.qty))
 [world.get_product_name(r.pid), r.remaining, r.eta]      item.set_text(3, "%.3f" % r.price)
 [world.get_product_name(r.pid), r.remaining, r.eta]      for i in 4:
 [world.get_product_name(r.pid), r.remaining, r.eta]          item.set_tooltip_text(i, "#%d　参考 %.3fG%s" % [r.id, r.reference, "" if r.registered else " 未登録"])
 [world.get_product_name(r.pid), r.remaining, r.eta]          if r.has("issued"):
 [world.get_product_name(r.pid), r.remaining, r.eta]              item.set_tooltip_text(i, item.get_tooltip_text(i) + "　発行 Day%d" % r.issued)
 [world.get_product_name(r.pid), r.remaining, r.eta]          if i >= 2:
 [world.get_product_name(r.pid), r.remaining, r.eta]              item.set_text_alignment(i, HORIZONTAL_ALIGNMENT_RIGHT)
 [world.get_product_name(r.pid), r.remaining, r.eta]      if key == _pid and local:
 [world.get_product_name(r.pid), r.remaining, r.eta]          item.select(0)
 [world.get_product_name(r.pid), r.remaining, r.eta]  if root.get_child_count() == 0 and record.status == "known":
 [world.get_product_name(r.pid), r.remaining, r.eta]      _market_status.text += "　該当注文なし"
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _market.get_selected() == null:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _pid = ""
 [world.get_product_name(r.pid), r.remaining, r.eta]  else:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _market.scroll_to_item(_market.get_selected())
 [world.get_product_name(r.pid), r.remaining, r.eta]  _refreshing = false
 [world.get_product_name(r.pid), r.remaining, r.eta]  _render_quote()
 [world.get_product_name(r.pid), r.remaining, r.eta]  _highlight()


func _highlight() -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  var gold := Color("ffda91")
 [world.get_product_name(r.pid), r.remaining, r.eta]  var step: int = _guide.step
 [world.get_product_name(r.pid), r.remaining, r.eta]  _day.modulate = gold if step == 3 else Color.WHITE
 [world.get_product_name(r.pid), r.remaining, r.eta]  _prepare.modulate = gold if step == 2 and _city == "RE0002" and _move.disabled else Color.WHITE
 [world.get_product_name(r.pid), r.remaining, r.eta]  _move.modulate = gold if step == 2 and _city == "RE0002" and not _move.disabled else Color.WHITE
 [world.get_product_name(r.pid), r.remaining, r.eta]  for item in _market.get_root().get_children():
 [world.get_product_name(r.pid), r.remaining, r.eta]      var key: String = item.get_metadata(0)
 [world.get_product_name(r.pid), r.remaining, r.eta]      var recommended := (step == 1 and key == _guide.BUY) or (step == 4 and key == _guide.SALE)
 [world.get_product_name(r.pid), r.remaining, r.eta]      item.set_custom_color(0, gold if recommended else Color.WHITE)


func _select_product(key: String) -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _refreshing or _busy or world.player.enroute:
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  if world.products.has(key):
 [world.get_product_name(r.pid), r.remaining, r.eta]      _city = world.player.city
 [world.get_product_name(r.pid), r.remaining, r.eta]      _direction.current_tab = 1
 [world.get_product_name(r.pid), r.remaining, r.eta]      _pid = ""
 [world.get_product_name(r.pid), r.remaining, r.eta]      _refresh()
 [world.get_product_name(r.pid), r.remaining, r.eta]      for item in _market.get_root().get_children():
 [world.get_product_name(r.pid), r.remaining, r.eta]          if item.get_metadata(0).get_slice("/", 2) == key:
 [world.get_product_name(r.pid), r.remaining, r.eta]              item.select(0)
 [world.get_product_name(r.pid), r.remaining, r.eta]              _market.scroll_to_item(item)
 [world.get_product_name(r.pid), r.remaining, r.eta]              return
 [world.get_product_name(r.pid), r.remaining, r.eta]      _quote_details.text = "この商品の買い手はいません"
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _city != world.player.city:
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  _pid = key
 [world.get_product_name(r.pid), r.remaining, r.eta]  _refreshing = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quantity.value = 1
 [world.get_product_name(r.pid), r.remaining, r.eta]  _refreshing = false
 [world.get_product_name(r.pid), r.remaining, r.eta]  _render_quote()


func _render_quote() -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _refreshing:
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  var buying := _direction.current_tab == 0
 [world.get_product_name(r.pid), r.remaining, r.eta]  _confirm.text = "購入を確定" if buying else "売却を確定"
 [world.get_product_name(r.pid), r.remaining, r.eta]  _confirm.disabled = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  _maximum.disabled = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quantity.editable = false
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quote = {}
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quote_details.tooltip_text = ""
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quote_details.text = "注文を選択してください"
 [world.get_product_name(r.pid), r.remaining, r.eta]  if world.player.enroute or _city != world.player.city:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _quote_details.text = "現地でのみ取引できます"
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _pid.is_empty():
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  var first: Dictionary = session.quote(_pid, 1)
 [world.get_product_name(r.pid), r.remaining, r.eta]  if first.is_empty() or (first.side == "sell") != buying:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _quote_details.text = "見積不可　注文を再選択してください"
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  _refreshing = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quantity.max_value = maxi(1, first.limit)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _refreshing = false
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quote = session.quote(_pid, int(_quantity.value))
 [world.get_product_name(r.pid), r.remaining, r.eta]  var q := _quote
 [world.get_product_name(r.pid), r.remaining, r.eta]  var after: int = q.used + (1 if buying else -1) * q.size * q.quantity
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quote_details.text = "%s × %d　上限 %d個　単価 %.3fG　総額 %.3fG\n容量 %d/個　合計 %d　売買後 %d / %d　税 %.3fG　%s %.3fG" % [
 [world.get_product_name(r.pid), r.remaining, r.eta]      world.get_product_name(q.pid), q.quantity, q.limit, q.price, q.gross, q.size,
 [world.get_product_name(r.pid), r.remaining, r.eta]      q.size * q.quantity, after, q.cap, q.tax, "支払" if buying else "手取", q.gross - q.tax]
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quote_details.tooltip_text = "#%d　参考 %.3fG" % [q.id, session.core._regional_reference[q.city][q.pid]]
 [world.get_product_name(r.pid), r.remaining, r.eta]  if buying:
 [world.get_product_name(r.pid), r.remaining, r.eta]      var stock := world.get_market_external_stock(q.city, q.pid)
 [world.get_product_name(r.pid), r.remaining, r.eta]      _quote_details.tooltip_text += "　地元保護 %.3f　外販上限 %d" % [
 [world.get_product_name(r.pid), r.remaining, r.eta]          stock.protected + stock.extra_protection, stock.purchase_limit]
 [world.get_product_name(r.pid), r.remaining, r.eta]  if q.limit < 1:
 [world.get_product_name(r.pid), r.remaining, r.eta]      var reason := "貨物不足"
 [world.get_product_name(r.pid), r.remaining, r.eta]      if q.balance < q.price:
 [world.get_product_name(r.pid), r.remaining, r.eta]          reason = "支払資金不足"
 [world.get_product_name(r.pid), r.remaining, r.eta]      elif buying:
 [world.get_product_name(r.pid), r.remaining, r.eta]          reason = "容量不足" if after > q.cap else "外販可能在庫なし"
 [world.get_product_name(r.pid), r.remaining, r.eta]      _quote_details.text += "\n取引不可　" + reason
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  _quantity.editable = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  _maximum.disabled = false
 [world.get_product_name(r.pid), r.remaining, r.eta]  _confirm.disabled = false


func _prepare_move() -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _busy:
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  _move_quote = session.move_quote(_city)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _move.disabled = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _move_quote.is_empty():
 [world.get_product_name(r.pid), r.remaining, r.eta]      _route.text = "隣接する陸路の都市を選択してください"
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  var f := _move_quote
 [world.get_product_name(r.pid), r.remaining, r.eta]  _route.text = "%sまで%d日\n旅費 %.3fG ＋ 通行税 %.3fG ＋ 道路料 %.3fG ＝ %.3fG" % [
 [world.get_product_name(r.pid), r.remaining, r.eta]      world.get_city_name(_city), f.days, f.travel, f.tax, f.toll, f.total]
 [world.get_product_name(r.pid), r.remaining, r.eta]  _move.disabled = f.total > world.player.cash
 [world.get_product_name(r.pid), r.remaining, r.eta]  _highlight()
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _move.disabled:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _route.text += "　資金不足"


func _travel() -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  if not _move.disabled:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _execute("depart", _move_quote)


func _trade() -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  if not _confirm.disabled:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _execute("trade", _quote)


func _advance() -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  if not _day.disabled:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _execute("day", {})


func _input(_event: InputEvent) -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _busy:
 [world.get_product_name(r.pid), r.remaining, r.eta]      get_viewport().set_input_as_handled()


func _execute(action: String, q: Dictionary) -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  if _busy:
 [world.get_product_name(r.pid), r.remaining, r.eta]      return
 [world.get_product_name(r.pid), r.remaining, r.eta]  _busy = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  _map.set_map_input_enabled(false)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _notice.text = "処理中…"
 [world.get_product_name(r.pid), r.remaining, r.eta]  await get_tree().process_frame
 [world.get_product_name(r.pid), r.remaining, r.eta]  await get_tree().process_frame
 [world.get_product_name(r.pid), r.remaining, r.eta]  match action:
 [world.get_product_name(r.pid), r.remaining, r.eta]      "trade":
 [world.get_product_name(r.pid), r.remaining, r.eta]          if session.trade(q):
 [world.get_product_name(r.pid), r.remaining, r.eta]              _notice.text = "%s ×%d　%s %.3fG" % [world.get_product_name(q.pid), q.quantity,
 [world.get_product_name(r.pid), r.remaining, r.eta]                  "支払" if q.side == "sell" else "手取", q.gross - q.tax]
 [world.get_product_name(r.pid), r.remaining, r.eta]          else:
 [world.get_product_name(r.pid), r.remaining, r.eta]              _notice.text = "取引不可　条件を再確認してください"
 [world.get_product_name(r.pid), r.remaining, r.eta]      "depart":
 [world.get_product_name(r.pid), r.remaining, r.eta]          _notice.text = "出発しました" if session.depart(q) else "出発条件を再確認してください"
 [world.get_product_name(r.pid), r.remaining, r.eta]      "day":
 [world.get_product_name(r.pid), r.remaining, r.eta]          var report: Dictionary = session.advance()
 [world.get_product_name(r.pid), r.remaining, r.eta]          _notice.text = "Day %d　日次更新完了" % world.day if not report.is_empty() else "日次処理停止"
 [world.get_product_name(r.pid), r.remaining, r.eta]  # Drain input queued during synchronous settlement before enabling controls.
 [world.get_product_name(r.pid), r.remaining, r.eta]  await get_tree().process_frame
 [world.get_product_name(r.pid), r.remaining, r.eta]  _busy = false
 [world.get_product_name(r.pid), r.remaining, r.eta]  _refresh()


func _build_ledger() -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  _body.add_child(HSeparator.new())
 [world.get_product_name(r.pid), r.remaining, r.eta]  var row := _row(_body)
 [world.get_product_name(r.pid), r.remaining, r.eta]  var log_box := VBoxContainer.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  row.add_child(log_box)
 [world.get_product_name(r.pid), r.remaining, r.eta]  log_box.size_flags_horizontal = SIZE_EXPAND_FILL
 [world.get_product_name(r.pid), r.remaining, r.eta]  var title := Label.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  title.text = "行動ログ　／　直近200件"
 [world.get_product_name(r.pid), r.remaining, r.eta]  title.modulate = _accent
 [world.get_product_name(r.pid), r.remaining, r.eta]  log_box.add_child(title)
 [world.get_product_name(r.pid), r.remaining, r.eta]  log_box.add_child(_history)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _history.size_flags_vertical = SIZE_EXPAND_FILL
 [world.get_product_name(r.pid), r.remaining, r.eta]  _history.selection_enabled = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  _history.scroll_following = true
 [world.get_product_name(r.pid), r.remaining, r.eta]  _history.add_theme_font_size_override("normal_font_size", 22)
 [world.get_product_name(r.pid), r.remaining, r.eta]  var summary := VBoxContainer.new()
 [world.get_product_name(r.pid), r.remaining, r.eta]  row.add_child(summary)
 [world.get_product_name(r.pid), r.remaining, r.eta]  summary.custom_minimum_size.x = 790
 [world.get_product_name(r.pid), r.remaining, r.eta]  summary.add_child(_result)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _result.add_theme_font_size_override("font_size", 28)
 [world.get_product_name(r.pid), r.remaining, r.eta]  summary.add_child(_totals)
 [world.get_product_name(r.pid), r.remaining, r.eta]  _totals.add_theme_font_size_override("font_size", 22)


func _show_ledger(unsold: float) -> void:
 [world.get_product_name(r.pid), r.remaining, r.eta]  var ledger = get_parent().ledger
 [world.get_product_name(r.pid), r.remaining, r.eta]  var history := "\n".join(ledger.lines)
 [world.get_product_name(r.pid), r.remaining, r.eta]  if history != _history.text:
 [world.get_product_name(r.pid), r.remaining, r.eta]      _history.text = history
 [world.get_product_name(r.pid), r.remaining, r.eta]      _history.scroll_to_line(maxi(0, ledger.lines.size() - 1))
 [world.get_product_name(r.pid), r.remaining, r.eta]  _result.modulate = _accent if ledger.profit() >= 0 else Color("ffad98")
 [world.get_product_name(r.pid), r.remaining, r.eta]  _result.text = "実現損益　%+.3f G　　 現金増減　%+.3f G" % [
 [world.get_product_name(r.pid), r.remaining, r.eta]      ledger.profit(), world.player.cash - 500.0]
 [world.get_product_name(r.pid), r.remaining, r.eta]  _totals.text = "累計仕入 %.3f G　 未売原価 %.3f G\n卸総額 %.3f　税 %.3f　手取 %.3f G\n売却済原価 %.3f G　 移動実費 %.3f G" % [
 [world.get_product_name(r.pid), r.remaining, r.eta]      ledger.purchases, unsold, ledger.gross, ledger.tax, ledger.gross - ledger.tax, ledger.sold_cost, ledger.travel]
