extends RefCounted

static var stream: FileAccess


static func record(tag: String, day: int, value):
    if stream == null:
        stream = FileAccess.open(OS.get_cmdline_user_args()[0]+".obs",FileAccess.WRITE)
    stream.store_line(JSON.stringify([tag,day,value],"",true,true))


static func allocated(day, purpose, claims):
    if purpose == null:
        return
    var result := {}
    for key in claims:
        if not key.ends_with(":PR057:maintenance"):
            continue
        var c = claims[key].city_id
        var buyer = "industry:"+key.trim_suffix(":PR057:maintenance")
        result[key] = [claims[key].products.PR057,purpose.available(c,"PR057",buyer),
            purpose.rows[c].get("PR057",{})]
    record("allocation",day,result)


static func forecast(day, intent, row, market, receipts, prior):
    if intent.pid=="PR057":
        record("forecast",day,[intent,row,market,receipts,prior])


static func book(day, result):
    var tools := {}
    for key in result.book.open:
        if key.get_slice("/",2)=="PR057":
            tools[key] = [result.book.open[key],result.offers[key]]
    record("book",day,tools)
