extends RefCounted
## Display-only totals live with the sandbox owner, independent of log rollover.
var revision := 0
var purchases := 0.0
var gross := 0.0
var tax := 0.0
var sold_cost := 0.0
var travel := 0.0
var lines := PackedStringArray()


func record(number: int, e: Dictionary, w: World) -> void:
    if number <= revision:
        return
    revision = number
    var city := w.get_city_name(e.get("city", w.player.city))
    var text := "Day %d　%s　" % [e.day, city]
    if e.has("side"):
        var product := "%s ×%d @ %.3fG" % [w.get_product_name(e.pid), e.quantity, e.price]
        if e.side == "sell":
            purchases += e.gross
            text += "仕入　%s　支払 %.3fG" % [product, e.gross]
        else:
            gross += e.gross
            tax += e.tax
            sold_cost += cost(e.fifo)
            text += "卸売　%s　総額 %.3fG　税 %.3fG　手取 %.3fG" % [product, e.gross, e.tax, e.gross - e.tax]
    elif e.has("dest"):
        travel += e.total
        text += "→ %s 出発　旅費 %.3f　通行税 %.3f　道路料 %.3f　計 %.3fG" % [
            w.get_city_name(e.dest), e.travel, e.tax, e.toll, e.total]
    elif e.arrived:
        text += "到着"
    elif w.player.enroute:
        text += "%sへ移動中" % w.get_city_name(w.player.dest)
    else:
        text += "待機　市場更新"
    lines.append(text)
    if lines.size() > 200:
        lines.remove_at(0)


func cost(lots: Array) -> float:
    var total := 0.0
    for lot in lots:
        total += lot.quantity * lot.cost
    return total


func profit() -> float:
    return gross - tax - sold_cost - travel
