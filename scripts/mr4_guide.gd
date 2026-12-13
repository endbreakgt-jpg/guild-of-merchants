extends HBoxContainer
## Observes committed events only. The view handles all selections and actions.
signal target_requested(step: int)

const BUY := "RE0001/free/PR001/sell"
const SALE := "RE0002/industry:RE0002:SAWMILL/PR001/buy"
var step := 1
var active := true
var bought := 0
var sold := 0
var message := Label.new()
var target := Button.new()
var toggle := Button.new()


func _ready() -> void:
    add_theme_constant_override("separation", 12)
    message.size_flags_horizontal = SIZE_EXPAND_FILL
    message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    message.modulate = Color("ffda91")
    add_child(message)
    target.modulate = message.modulate
    target.text = "対象を選択"
    target.pressed.connect(func(): target_requested.emit(step))
    add_child(target)
    toggle.pressed.connect(func():
        active = not active
        display())
    add_child(toggle)
    display()


func observe(event: Dictionary, player: Dictionary) -> void:
    if not active or step == 6:
        return
    var key: String = event.get("key", "")
    if key == BUY and step <= 2:
        bought += event.quantity
        step = 2
    elif step == 2 and event.get("dest") == "RE0002" and player.enroute and player.cargo.get("PR001", 0) >= bought:
        step = 3
    elif step == 3 and event.has("arrived"):
        if event.arrived and player.city == "RE0002":
            step = 4
    elif step == 4 and key == SALE:
        sold += event.quantity
        if sold == bought:
            step = 5
    else:
        step = 6
    display()


func display() -> void:
    target.visible = active and step in [1, 2, 4]
    toggle.text = "自由交易へ" if active else "ガイド説明"
    if not active:
        step = 6
        message.text = "自由交易　｜　現地で仕入れ、訪問記録や週報を参考に次の市場を選びましょう。"
        return
    match step:
        1:
            message.text = "1 / 5　Boroughambeの製材所へ丸太を届けましょう。Durtonで丸太2個の支払額と容量を確認し、購入を確定。到着時の注文・利益は変動します。"
        2:
            message.text = "2 / 5　丸太%d個を仕入れました。隣接一覧からBoroughambeを選び「移動準備」で費用を確認して「出発」。" % bought
        3:
            message.text = "3 / 5　右上の「移動を1日進める」で到着まで進みます。移動中も市場は日々変わります。"
        4:
            message.text = "4 / 5　所持品の丸太を選び、製材向けの手取と数量（残り%d個）を確認して売却。買い手がなければ自由交易へ。" % (bought - sold)
        5:
            message.text = "5 / 5　丸太%d個の卸売が完了しました。下の実現損益で往路の結果を確認し、自由交易へ。復路費は含みません。" % sold
        6:
            message.text = "自由交易　｜　基本は「購入 → 隣接都市 → 移動準備 → 出発 → 日送り → 現地で売却」。下の収支は試遊開始からの累計です。"
