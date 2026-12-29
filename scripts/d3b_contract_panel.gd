extends VBoxContainer

signal close_requested
signal destination_requested(city: String)

var world: World
var _tab := OptionButton.new()
var _items := ItemList.new()
var _details := Label.new()
var _feedback := Label.new()
var _prepare := Button.new()
var _confirm := Button.new()
var _destination := Button.new()
var _headline := Label.new()
var _selected := -1
var _entry := {}
var _quote := {}


func _ready() -> void:
    custom_minimum_size.x = 435
    add_child(_headline)
    add_child(_tab)
    _tab.add_item("現在地の募集")
    _tab.add_item("受諾済み・履歴")
    _tab.item_selected.connect(func(_index):
        _selected = -1
        _quote.clear()
        _feedback.text = ""
        render())
    add_child(_items)
    _items.size_flags_vertical = SIZE_EXPAND_FILL
    _items.item_selected.connect(func(index):
        _selected = _items.get_item_metadata(index)
        _quote.clear()
        _feedback.text = ""
        render())
    for label in [_details, _feedback]:
        label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        add_child(label)
    var actions := HBoxContainer.new()
    add_child(actions)
    _add_button(actions, _prepare, "受諾条件を確認", _prepare_action)
    _add_button(actions, _confirm, "確定", _commit_action)
    _add_button(actions, _destination, "納品先をMAPで見る", func():
        destination_requested.emit(str(_entry.payload.dst)))
    _add_button(actions, Button.new(), "閉じる", func(): close_requested.emit())


func _add_button(row: HBoxContainer, button: Button, label: String, action: Callable) -> void:
    button.text = label
    button.pressed.connect(action)
    row.add_child(button)


func open_board() -> void:
    _tab.select(0)
    _quote.clear()
    _entry.clear()
    _selected = -1
    _feedback.text = ""
    show()
    render()
    _tab.grab_focus()


func _label(status: String) -> String:
    return {"OFFERED": "募集中", "ACTIVE": "受諾中", "DONE": "納品済", "CANCELLED": "取消", "EXPIRED": "期限切れ"}.get(status, status)


func render() -> void:
    if not visible:
        return
    var history := world.d3b_contract_history()
    var count := 0
    for entry in history:
        count += int(entry.status == "ACTIVE")
    var province := world.get_city_province_id(world.player.city)
    _headline.text = "%s / %s 信用 %.3f / 受諾中 %d/3" % [
        world.get_city_name(world.player.city), province, world.get_province_reputation(province), count]
    var rows := world.d3b_contract_board() if _tab.selected == 0 else history
    _items.clear()
    _entry = {}
    for entry in rows:
        var p: Dictionary = entry.payload
        var index := _items.add_item("#%d 商品調達 %s ×%d / %s / Day %d / %s" % [
            entry.id, world.get_product_name(p.pid), p.qty, world.get_city_name(p.dst), entry.deadline, _label(entry.status)])
        _items.set_item_metadata(index, entry.id)
        if entry.id == _selected:
            _entry = entry
            _items.select(index)
    _confirm.disabled = _quote.is_empty() or _entry.is_empty()
    _destination.disabled = _entry.is_empty()
    _prepare.disabled = true
    _details.text = "有効な募集はありません。掲示は日次で更新されます。" if _tab.selected == 0 else "契約履歴はありません"
    if _entry.is_empty():
        if not rows.is_empty():
            _details.text = "契約を選んでください"
        return
    var p: Dictionary = _entry.payload
    var reward: Dictionary = _entry.reward
    _details.text = "%s発行 / %s掲示 Day %d / 納品先 %s\n商品調達 %s ×%d、容量 %d（%d/個）、適格貨物 %d個\n" % [
        _entry.issuer_province, world.get_city_name(_entry.board_city), _entry.posted_day, world.get_city_name(p.dst),
        world.get_product_name(p.pid), p.qty, p.capacity, p.size, _entry.get("eligible_qty", 0)]
    _details.text += "商品対価 %.3fG / 手数料 %.3fG / 税 %.3fG / 受取 %.3fG\n期限 Day %d（残り %d日） / %s" % [
        reward.goods, reward.fee, reward.tax, reward.net, _entry.deadline, maxi(0, _entry.deadline - world.day), _label(_entry.status)]
    if _entry.status == "OFFERED" or _entry.status == "ACTIVE":
        _prepare.text = "受諾条件を確認" if _entry.status == "OFFERED" else "取消条件を確認"
        _prepare.disabled = false
        _details.text += " / 信用 成功 %+d・失敗 %+d" % [_entry.credit_success, _entry.credit_failure]
    else:
        _details.text += " / Day %d / 信用 %+.3f" % [_entry.resolved_day, _entry.credit_applied]


func _prepare_action() -> void:
    var offered: bool = _entry.status == "OFFERED"
    var result := world.d3b_contract_quote(_selected) if offered else world.d3b_contract_cancel_quote(_selected)
    _quote = result if result.ok else {}
    _confirm.disabled = _quote.is_empty()
    if not result.ok:
        _feedback.text = str(result.error)
    elif offered:
        var warnings: Array = result.warnings
        _feedback.text = "受諾して報酬を確保しますか？" + ("\n" + "\n".join(warnings) if not warnings.is_empty() else "")
    else:
        _feedback.text = "取消で報酬を返金し、信用が下がります。自己貨物は残ります。"


func _commit_action() -> void:
    if _quote.is_empty():
        return
    var result := world.d3b_contract_accept(_selected, _quote) if _quote.contract.status == "OFFERED" else world.d3b_contract_cancel(_selected, _quote)
    _quote.clear()
    _feedback.text = "契約を更新しました" if result.ok else str(result.error)
    if result.ok:
        _tab.select(1)
    render()
