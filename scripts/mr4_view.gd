extends "res://scripts/d3a_sandbox_view.gd"

var session
var labels := {"free": "外販", "household": "生活", "business": "事業", "public": "公共"}


func _ready() -> void:
    session = get_parent().market
    var reader := CsvLoader.new()
    for group in ["base", "processing"]:
        for row in reader.load_csv_dicts("res://data/economy_v1/" + group + "_types.csv"):
            labels[row.type_id] = row.name
    reader.free()
    super._ready()
    _turn.hide()
    _direction.item_selected.connect(func(_i): _refresh())
    _quantity.max_value = 40
    _market_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    _market.allow_reselect = true


func _advance(_one_turn: bool) -> void:
    _move_quote.clear()
    _day.disabled = true
    if session.advance().is_empty():
        _notice.text = "日次処理停止 " + session.stopped
        _refresh()


func _prepare_move() -> void:
    _move_quote = session.move_quote(_city)
    _move.disabled = true
    if _move_quote.is_empty():
        _notice.text = "隣接する陸路の都市を選択してください"
        return
    var f := _move_quote
    _notice.text = "%sまで%d日　旅費 %.3fG ＋ 通行税 %.3fG ＋ 道路料 %.3fG ＝ %.3fG" % [
        world.get_city_name(_city), f.days, f.travel, f.tax, f.toll, f.total]
    _move.disabled = f.total > world.player.cash
    if _move.disabled:
        _notice.text += "　資金不足"


func _travel() -> void:
    _move.disabled = true
    var q := _move_quote
    _move_quote = {}
    if not session.depart(q):
        _notice.text = "出発条件を再確認してください"


func _refresh() -> void:
    _refreshing = true
    _pid = ""
    _quote = {}
    _move_quote = {}
    var travelling: bool = world.player.enroute
    var local: bool = not travelling and _city == world.player.city
    _day.disabled = not session.stopped.is_empty()
    _map_switch.disabled = travelling
    _map.set_map_input_enabled(_map_mode and not travelling)
    _prepare.disabled = travelling or local or _day.disabled
    _move.disabled = true
    _confirm.disabled = true
    _title.text = "MR-4　Day %d　%s　現金 %.3fG　積載 %d / %d" % [
        world.day, world.get_city_name(world.player.city), world.player.cash, session.used(), world.player.cap]
    _notice.text = "新規注文と増量は翌日更新。遠隔情報は到着時に再確認してください。"
    if travelling:
        _notice.text = "%sへ移動中　Day %d に到着。翌日まで待機で進みます。" % [
            world.get_city_name(world.player.dest), world.player.arrival_day]
    if _day.disabled:
        _notice.text = "停止 " + session.stopped
    for i in range(_cities.item_count):
        if _cities.get_item_metadata(i) == _city:
            _cities.select(i)
    _cargo.clear()
    for p in world.player.cargo:
        _cargo.add_item("%s ×%d" % [world.get_product_name(p), world.player.cargo[p]])
        _cargo.set_item_metadata(_cargo.item_count - 1, p)
    _market.clear()
    var record: Dictionary = session.intel.market(world, _city)
    _market_status.text = {"unobserved": "未観測", "first_report_pending": "初報未着",
        "expired": "期限切れ"}.get(record.status, "")
    if record.has("age"):
        _market_status.text += "%s　観測日%d / 受信日%d（%d日前）" % [
            {"local": "現地", "visit": "訪問", "weekly": "週報"}.get(record.get("source", ""), ""),
            record.observed_day, record.received_day, record.age]
    for key in record.get("rows", {}):
        var r: Dictionary = record.rows[key]
        if (r.side == "sell") != (_direction.selected == 0):
            continue
        var name: String = labels.get(r.purpose, "産業 " + str(labels.get(r.purpose.get_slice(":", 2), r.purpose)))
        _market.add_item("#%d %s　%s ×%d　%.3fG%s" % [r.id, world.get_product_name(r.pid),
            name, r.qty, r.price, "" if r.registered else " 未登録"])
        _market.set_item_metadata(_market.item_count - 1, key)
    if _market.item_count == 0 and record.status == "known":
        _market_status.text += "　該当注文なし"
    _quote_details.text = "注文を選択してください" if local else "現地でのみ取引できます"
    _refreshing = false


func _select_product(key: String) -> void:
    if _refreshing or world.player.enroute or _city != world.player.city:
        return
    if world.products.has(key):
        _refresh()
        for i in range(_market.item_count):
            if _market.get_item_metadata(i).get_slice("/", 2) == key:
                _market.select(i)
                _select_product(_market.get_item_metadata(i))
                return
        _quote_details.text = "この商品の買い手はいません"
        return
    _pid = key
    _quantity.value = 1
    _render_quote()


func _refresh_quote() -> void:
    _confirm.disabled = true


func _render_quote() -> void:
    _confirm.disabled = true
    _quote = session.quote(_pid, int(_quantity.value))
    if _quote.is_empty():
        return
    var q := _quote
    var purchase: bool = q.side == "sell"
    var after: int = q.used + (1 if purchase else -1) * q.size * q.quantity
    var v := world.get_market_external_stock(q.city, q.pid)
    var ref: float = session.core._regional_reference[q.city][q.pid]
    _quote_details.text = "参考 %.3fG / 単価 %.3fG　公開%d・可能%d\n1個容量%d / 選択%d / 売買後%d　総額%.3fG" % [
        ref, q.price, q.remaining, q.limit, q.size, q.size * q.quantity, after, q.gross]
    if purchase:
        _quote_details.text += "\n地元保護 %.3f個 / 外販上限 %d個" % [v.protected + v.extra_protection, v.purchase_limit]
    else:
        _quote_details.text += "\n税 %.3fG / 手取 %.3fG" % [q.tax, q.gross - q.tax]
    _confirm.disabled = q.quantity > q.limit
    if _confirm.disabled:
        _quote_details.text += "　" + ("注文残不足" if q.quantity > q.remaining else
            ("支払資金不足" if q.gross > q.balance else ("容量不足" if purchase else "貨物不足")))


func _trade() -> void:
    var q := _quote
    _quote = {}
    _confirm.disabled = true
    if not session.trade(q):
        _notice.text = "条件が変わりました。注文を再選択してください。"
    else:
        _notice.text = "%s ×%d　%s %.3fG" % [world.get_product_name(q.pid), q.quantity,
            "支払" if q.side == "sell" else "受取", q.gross - q.tax]
