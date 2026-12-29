"""Read-only projection of one cached run over localhost."""
import json
import math
import re
import sqlite3
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from contract import CLASSES, IMAGE, LOTS, READABLE_SCHEMAS, digest, dump, geography, require
from importer import file_identity, read_db
from land_view import actor_day, event_page, named_funds, panel as land_panel, prices as land_prices, route_totals, settlement_page
from run_compare import compare as compare_runs

ASSETS = {
    "/": ("index.html", "text/html; charset=utf-8"),
    "/app.js": ("app.js", "text/javascript; charset=utf-8"),
    "/style.css": ("style.css", "text/css; charset=utf-8"),
}
STATIC = Path(__file__).with_name("web")


def metadata(db):
    version = db.execute("PRAGMA user_version").fetchone()[0]
    require(version in READABLE_SCHEMAS, "未対応の observer DB schema")
    meta = json.loads(db.execute("SELECT body FROM metadata").fetchone()[0])
    require(meta["observer_schema"] == version, "manifest schema 不一致")
    if version == 1:
        meta.update(source_kind="d1",
                    price_policy=None if meta["kind"] == "aggregate" and not meta.get("header_evidence") else "closed_fixed")
    return meta


def one(db, sql, parameters):
    row = db.execute(sql, parameters).fetchone()
    return dict(row) if row else None


def group_rates(classes, group, aggregate=False):
    if classes is None:
        return dict(value=None, status="未取得")
    rows = [row for key, row in classes.items() if key.split(":")[1] == group]
    if aggregate:
        demand = sum(row["desired"] for row in rows)
        filled = sum(row["normal"] + row["substitute"] for row in rows)
    else:
        demand = sum(row[CLASSES.index("u") - 1] for row in rows)
        filled = sum(row[CLASSES.index("normal") - 1] + row[CLASSES.index("substituted") - 1] for row in rows)
    return dict(value=filled / demand if demand else None, status="観測" if demand else "対象外",
                filled=filled, demand=demand)


def class_rows(rows):
    return [dict(zip(CLASSES, [key, *value], strict=True)) for key, value in rows.items()]


def price_projection(base, row, *, fixed=None, category=None, minimum=None):
    info = dict(base=base, price_class=category)
    if fixed is not None:
        return info | dict(mid=fixed, bid=fixed, ask=fixed, ratio=1, phase="fixed")
    if row is None:
        return info
    values = json.loads(row["body"])
    if row["phase"] == "aggregate":
        ratio = values["end_mid_ratio"]
        mid = ratio * base
        return info | dict(mid=mid, ratio=ratio, ema=values["end_ema"], target=values["target_units"],
                           pricing_qty=values["end_stock"], local_floor=bool(values["end_floor_target"]),
                           mid_floor=ratio == minimum, stats=values, line=row["line"], phase=row["phase"])
    mid = values["mid"]
    opening = values.get("opening_mid")
    result = info | values | dict(ratio=mid / base, line=row["line"], phase=row["phase"],
                                  mid_floor=mid == minimum * base)
    if opening is not None:
        result.update(move_pct=100 * (mid - opening) / opening,
                      local_floor=values["local_target"] == minimum * base,
                      pricing_qty=values["qty"])
    return result


def price_rows(db, meta, day, city, product):
    if meta["source_kind"] not in ("d2a", "land_trial"):
        return {}
    if meta["kind"] == "aggregate":
        query = """SELECT city,key AS product,line,body,'aggregate' AS phase FROM aggregate
                    WHERE kind='prices' AND (city=? OR key=?)"""
        parameters = (city, product)
    else:
        query = "SELECT city,product,line,body,phase FROM price_day WHERE day=? AND (city=? OR product=?)"
        parameters = (day, city, product)
    return {(row["city"], row["product"]): row for row in db.execute(query, parameters)}


def land_market_source(meta, day, daily_line, checkpoint_line):
    if day == meta["start"]:
        return checkpoint_line, "initial_checkpoint"
    if meta["kind"] == "off":
        return (checkpoint_line, "final_checkpoint") if checkpoint_line is not None else (None, None)
    return daily_line, "after_land_commit"


def market_rows(db, meta, day, city, product):
    aggregate = meta["kind"] == "aggregate"
    land = meta["source_kind"] == "land_trial"
    variable = meta["source_kind"] == "d2a"
    prices = price_rows(db, meta, day, city, product)
    params = meta.get("price_parameters", {})
    query = """SELECT n.city,n.product,n.registered,n.price,n.body AS nominal,
                      m.qty,m.body AS observed,a.body AS summary,a.line
                 FROM nominal n
                 LEFT JOIN market m ON m.day=? AND m.city=n.city AND m.product=n.product
                 LEFT JOIN aggregate a ON a.kind='markets' AND a.city=n.city AND a.key=n.product
                WHERE n.city=? OR n.product=? ORDER BY n.city,n.product"""
    if land:
        lines = one(db, """SELECT d.line, c.line AS checkpoint_line FROM days d
                            LEFT JOIN checkpoints c USING(day) WHERE d.day=?""", (day,))
        market_line, phase = land_market_source(meta, day, lines["line"], lines["checkpoint_line"])
    for record in db.execute(query, (day, city, product)):
        row = dict(record)
        pid = row["product"]
        registered = row["registered"]
        info = meta["products"][pid]
        row["market_status"] = ("非流通" if info["initial_flow"] != "A" or pid == "PR081"
                                else {None: "不明", 0: "未登録", 1: "登録済み"}[registered])
        row["nominal"] = json.loads(row["nominal"])
        row["observed"] = json.loads(row["observed"]) if row["observed"] else None
        row["summary"] = json.loads(row["summary"]) if row["summary"] else None
        if aggregate:
            # CSV stock=0 also appears for pairs with no market.
            row["qty"] = row["summary"]["stock"] if registered != 0 and row["market_status"] != "非流通" else None
        row["qty_status"] = ("集計期末" if aggregate else "観測") if row["qty"] is not None else (
            "対象外" if row["market_status"] in ("非流通", "未登録") else "未取得")
        row["reference"] = row["price"] if row["price"] is not None else (
            info["base"] if row["market_status"] not in ("非流通",) else None)
        row["reference_status"] = "固定相場" if row["price"] is not None else "マスター参考"
        if land:
            known_day = day == meta["start"] or (meta["complete"] and day == meta["end"]) or meta["kind"] != "off"
            row["market_status"] = ("非流通" if row["market_status"] == "非流通" else
                                    "登録済み" if row["observed"] else "未登録" if known_day else "不明")
            row["qty_status"] = "観測" if row["observed"] else ("対象外" if known_day or row["market_status"] == "非流通" else "未取得")
            record = prices.get((row["city"], pid))
            row["market_line"] = market_line if row["observed"] is not None else None
            row["price_info"] = land_prices(row["observed"], json.loads(record["body"]) if record else None,
                                             info["base"], record["line"] if record else row["market_line"], phase)
            row["price"] = row["price_info"].get("mid")
            row["reference"], row["reference_status"] = info["base"], "基準価格"
            if record:
                row["observed"].update(row["price_info"]["flow"])
        elif variable:
            info = price_projection(info["base"], prices.get((row["city"], pid)),
                                    category=params["classes"].get(pid), minimum=params["min_ratio"])
            row.update(price_info=info, price=info.get("mid"))
            row["reference"] = info["base"] if row["market_status"] != "非流通" else None
            row["reference_status"] = "基準価格" if registered else "マスター参考"
        else:
            row["price_info"] = price_projection(info["base"], None, fixed=row["price"])
        yield row


def snapshot(db, meta, day, city, product, group):
    result = dict(day=day, city=city, product=product, group=group, markets=list(market_rows(db, meta, day, city, product)))
    if meta["kind"] == "aggregate":
        docs = {}
        for kind in ("groups", "substitutions", "equipment"):
            docs[kind] = [(row["city"], row["key"], dict(json.loads(row["body"]), line=row["line"]))
                          for row in db.execute("SELECT city,key,body,line FROM aggregate WHERE kind=?", (kind,))]
        result["classes"] = [r for c, _, r in docs["groups"] if c == city]
        result["lots"] = [r for c, _, r in docs["substitutions"]
                          if (c == city and r["group"] == group) or product in (r["source"], r["target"])]
        result["equipment"] = [r for c, _, r in docs["equipment"] if c == city]
        city_groups = {cid: {} for cid in meta["cities"]}
        city_equipment = {cid: {} for cid in meta["cities"]}
        for c, key, row in docs["groups"]:
            city_groups[c][f"{c}:{key}"] = row
        for c, _, row in docs["equipment"]:
            city_equipment[c][row["placement"]] = row["ending"]
        result["layer"] = {c: dict(group=group_rates(city_groups[c], group, True), equipment=city_equipment[c])
                           for c in meta["cities"]}
        return result

    record = one(db, "SELECT line,digest,funds,residual FROM days WHERE day=?", (day,))
    result["source"] = dict(record, funds=json.loads(record["funds"]))
    if meta["source_kind"] == "land_trial":
        accounts = result["source"]["funds"]
        result["source"].update(funds=named_funds(accounts), accounts=accounts,
                                phase="initial_checkpoint" if day == meta["start"] else "after_land_commit")
        saved = one(db, "SELECT core_digest,body FROM land_day WHERE day=?", (day,))
        land = json.loads(saved["body"]) if saved else {}
        result["land"] = land_panel(db, day, city, product, land)
        result["land"]["actors"] = list(actor_day(db, meta, day, land))
        result["source"]["total_G"] = math.fsum(accounts.values())
        result["source"]["core_digest"] = saved["core_digest"] if saved else None
    if meta["source_kind"] == "d2a" and day > meta["start"]:
        result["source"]["phase"] = meta["price_phase"]
    selected = one(db, "SELECT line,body FROM checkpoints WHERE day=?", (day,))
    if selected:
        cp = json.loads(selected["body"])
        result["checkpoint"] = dict(
            line=selected["line"],
            maintenance={k: r for k, r in cp["production"]["maintenance"].items() if k.startswith(city + ":")},
            deferred={k: r for k, r in cp["household"]["deferred"].items() if k.startswith(city + ":")})
    result["layer"] = {}
    lots = []
    for row in db.execute("SELECT city,body FROM city_day WHERE day=?", (day,)):
        cid = row["city"]
        detail = json.loads(row["body"])
        result["layer"][cid] = dict(group=group_rates(detail["classes"], group),
                                    equipment=detail["industry"]["equipment"])
        if cid == city:
            result.update(classes=class_rows(detail["classes"]), industry=detail["industry"],
                          service=detail["service"], desired=detail["desired"], repayment=detail["repayment"])
        for entry in detail["lots"]:
            if (cid == city and entry[1] == group) or product in entry[4:6]:
                lots.append(dict(zip(LOTS, entry, strict=True)))
    if result["layer"]:
        result["lots"] = lots
    return result


def series(db, meta, city, product, group, placement):
    if meta["kind"] == "aggregate":
        return []
    land = meta["source_kind"] == "land_trial"
    result = {}
    for row in db.execute("""SELECT d.day,d.line,m.qty,d.funds,m.body,c.line AS checkpoint_line FROM days d
                             LEFT JOIN market m ON m.day=d.day AND m.city=? AND m.product=?
                             LEFT JOIN checkpoints c ON c.day=d.day ORDER BY d.day""",
                          (city, product)):
        funds = json.loads(row["funds"])
        if land:
            funds = named_funds(funds)
        result[row["day"]] = dict(day=row["day"], line=row["line"], qty=row["qty"],
                                  public=funds["public"][city], private=funds["private"][city],
                                  group=None, equipment=None)
        if land:
            point = result[row["day"]]
            point["market"] = json.loads(row["body"]) if row["body"] else None
            market_line, phase = land_market_source(meta, row["day"], row["line"], row["checkpoint_line"])
            point["market_line"] = market_line if point["market"] is not None else None
            point["market_phase"] = phase
    product_base = meta["products"][product]["base"]
    nominal = one(db, "SELECT price,body FROM nominal WHERE city=? AND product=?", (city, product))
    variable = meta["source_kind"] == "d2a"
    recorded = {}
    if variable or land:
        recorded = {row["day"]: row for row in db.execute(
            "SELECT day,line,phase,body FROM price_day WHERE city=? AND product=?", (city, product))}
    target = json.loads(nominal["body"])["target"]
    for day, point in result.items():
        if land:
            record = recorded.get(day)
            info = land_prices(point.pop("market"), json.loads(record["body"]) if record else None,
                               product_base, record["line"] if record else point["market_line"], point.pop("market_phase"))
            point["pricing_qty"] = info.get("pricing_qty")
        else:
            info = price_projection(product_base, recorded.get(day), fixed=None if variable else nominal["price"],
                                    minimum=meta.get("price_parameters", {}).get("min_ratio"))
        point.update({key: info.get(key) for key in ("base", "mid", "opening_mid", "bid", "ask", "local_target", "ratio")})
        point["target"] = target
        point["price_phase"] = info.get("phase")
        point["price_line"] = info.get("line")
    for row in db.execute("SELECT day,body FROM city_day WHERE city=? ORDER BY day", (city,)):
        data = json.loads(row["body"])
        point = result[row["day"]]
        point["group"] = group_rates(data["classes"], group)["value"]
        point["equipment"] = data["industry"]["equipment"].get(placement) if placement else None
    if land:
        for row in db.execute("SELECT day,body FROM land_forecast WHERE city=? AND product=?", (city, product)):
            item = json.loads(row["body"])
            result[row["day"]].update(buy=item.get("buy_qty", item.get("buy_floor")), sell=item.get("sell_floor"),
                                      acceptance=item.get("acceptance_target"))
    return list(result.values())


class Handler(BaseHTTPRequestHandler):
    def send(self, status, content_type, content):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(content)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy",
                         "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; frame-ancestors 'none'")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(content)

    def json(self, value, status=200):
        self.send(status, "application/json; charset=utf-8", dump(value).encode())

    def do_GET(self):
        try:
            require(self.headers.get("Host") == f"127.0.0.1:{self.server.server_port}", "Host が不正です")
            self.server.check_identities()
            path = urlsplit(self.path)
            require(not path.scheme and not path.netloc and not path.fragment, "URL が不正です")
            if path.path in ASSETS and not path.query:
                name, content_type = ASSETS[path.path]
                self.send(200, content_type, (STATIC / name).read_bytes())
            elif path.path == "/map.png" and not path.query and self.server.image:
                self.send(200, "image/png", self.server.image)
            elif path.path == "/api/meta" and not path.query:
                self.json(self.server.meta or {"empty": True})
            elif path.path == "/api/runs" and not path.query:
                self.json([m for _, m, _ in self.server.runs.values()])
            elif path.path == "/api/compare":
                self.compare_query(path.query)
            elif path.path in ("/api/events", "/api/routes", "/api/settlements", "/api/opportunities"):
                self.land_query(path)
            elif path.path in ("/api/day", "/api/series"):
                if not self.server.db:
                    self.json({"error": "DB 未指定"}, 404)
                    return
                self.query(path)
            else:
                self.json({"error": "許可されていないパス"}, 404)
        except (ValueError, KeyError) as error:
            self.json({"error": str(error)}, 400)
        except (sqlite3.Error, OSError):
            self.json({"error": "DB を読み取れません。対象 DB でサーバーを再起動してください"}, 500)

    def query(self, path):
        params = parse_qs(path.query, keep_blank_values=True, strict_parsing=True, max_num_fields=6)
        is_day = path.path == "/api/day"
        keys = {"run", "city", "product", "group", "day"} if is_day else {"run", "city", "product", "group", "placement"}
        require(set(params) == keys and all(len(v) == 1 and len(v[0]) <= 120 for v in params.values()),
                "クエリの項目または値が不正です")
        values = {k: v[0] for k, v in params.items()}
        source, meta, identity = self.server.run(values["run"])
        city, product, group = (values[k] for k in ("city", "product", "group"))
        require(values["run"] == meta["run_id"] and city in meta["cities"] and product in meta["products"]
                and group in meta["groups"], "run/都市/商品/生活群 ID が不正です")
        with closing(read_db(source)) as db:
            if file_identity(source) != identity:
                raise OSError("Server DB changed")
            if is_day:
                date = values["day"]
                require(date.isascii() and date.isdecimal() and (1 <= len(date) <= 6 if meta["source_kind"] == "land_trial" else len(date) == 3), "日付が不正です")
                day = int(date)
                require(meta["start"] <= day <= meta["end"]
                        and (meta["kind"] != "aggregate" or day == meta["end"]), "範囲外の日付")
                self.json(snapshot(db, meta, day, city, product, group))
            else:
                placement = values["placement"]
                suffix = placement.removeprefix(city + ":")
                require(not placement or (suffix != placement and suffix and
                                           all(c.isascii() and (c.isalnum() or c == "_") for c in suffix)),
                        "配置 ID が不正です")
                if placement and meta["kind"] == "full":
                    first = one(db, "SELECT body FROM city_day WHERE city=? ORDER BY day LIMIT 1", (city,))
                    require(first and placement in json.loads(first["body"])["industry"]["equipment"],
                            "配置 ID が不正です")
                self.json(series(db, meta, city, product, group, placement))

    def land_query(self, path):
        allowed = {
            "/api/events": {"run", "start", "end", "kind", "id", "cursor"},
            "/api/routes": {"run", "start", "end", "src", "dst"},
            "/api/settlements": {"run", "day", "city", "account"},
            "/api/opportunities": {"run", "day", "product", "src", "dst", "after"},
        }[path.path]
        params = parse_qs(path.query, keep_blank_values=True, strict_parsing=True, max_num_fields=6)
        require(set(params) == allowed and all(len(v) == 1 and len(v[0]) <= 80 for v in params.values()), "クエリが不正")
        v = {k: a[0] for k, a in params.items()}
        source, meta, identity = self.server.run(v["run"])
        require(meta["source_kind"] == "land_trial", "land DB が必要")

        def date(value):
            require(re.fullmatch(r"[0-9]{1,6}", value) is not None, "日付の形式が不正")
            parsed = int(value)
            require(meta["start"] <= parsed <= meta["end"], "範囲外の日付")
            return parsed

        with closing(read_db(source)) as db:
            if file_identity(source) != identity:
                raise OSError("Server DB changed")
            if path.path == "/api/opportunities":
                day = date(v["day"])
                require(v["product"] in meta["products"] and re.fullmatch(r"[0-9]{1,10}", v["after"])
                        and all(not v[k] or v[k] in meta["cities"] for k in ("src", "dst")), "商機の選択範囲が不正")
                available = bool(meta.get("opportunity", {}).get("details"))
                rows = []
                if available:
                    rows = [dict(json.loads(row["body"]), csv_line=row["sequence"]) for row in db.execute(
                        """SELECT sequence,body FROM land_opportunity
                            WHERE day=? AND product=? AND sequence>?
                              AND (?='' OR json_extract(body,'$.src')=?)
                              AND (?='' OR json_extract(body,'$.dst')=?)
                            ORDER BY sequence LIMIT 51""",
                        (day, v["product"], int(v["after"]), v["src"], v["src"], v["dst"], v["dst"]))]
                self.json(dict(available=available, rows=rows[:50], more=rows[49]["csv_line"] if len(rows) > 50 else None))
                return
            if path.path == "/api/settlements":
                day = date(v["day"])
                require(v["city"] in meta["cities"] and (not v["account"] or re.fullmatch(
                    r"(?:job:[1-9][0-9]*|warehouse:[1-9][0-9]*|NPC[0-9]+@[0-9]+)", v["account"])),
                    "都市/確保金 ID が不正")
                self.json(dict(available=meta["availability"]["events"] and day > meta["start"],
                               rows=settlement_page(db, day, v["city"], v["account"])))
                return
            start, end = date(v["start"]), date(v["end"])
            require(start <= end and end - start <= 360, "期間が不正")
            if path.path == "/api/routes":
                require((v["src"], v["dst"]) in {
                        direction for route in meta["routes"]
                        for direction in ((route["from"], route["to"]), (route["to"], route["from"]))}, "経路 ID が不正")
                self.json(dict(available=meta["availability"]["events"] and end > meta["start"],
                               rows=route_totals(db, start, end, (v["src"], v["dst"]))))
            else:
                kind, ident = v["kind"], v["id"]
                valid = {
                    "": not ident,
                    "city": ident in meta["cities"], "product": ident in meta["products"],
                    "actor": re.fullmatch(r"NPC[0-9]+", ident),
                    "job": re.fullmatch(r"[1-9][0-9]*", ident), "order": re.fullmatch(r"[1-9][0-9]*", ident),
                    "storage": re.fullmatch(r"[1-9][0-9]*", ident), "movement": re.fullmatch(r"NPC[0-9]+@[0-9]+", ident),
                }
                require(valid.get(kind), "絞込 ID が不正")
                cursor = (start, 0)
                if v["cursor"]:
                    require(re.fullmatch(r"[0-9]{1,6}:[0-9]{1,10}", v["cursor"]) is not None, "カーソルが不正")
                    cursor = tuple(map(int, v["cursor"].split(":")))
                    require(start <= cursor[0] <= end, "カーソルの日付が不正")
                self.json(dict(available=meta["availability"]["events"] and end > meta["start"],
                               **event_page(db, start, end, kind, ident, cursor)))

    def compare_query(self, query):
        params = parse_qs(query, keep_blank_values=True, strict_parsing=True, max_num_fields=5)
        require(set(params) == {"run", "other", "elapsed", "group", "tier"}
                and all(len(v) == 1 and len(v[0]) <= 80 for v in params.values()), "比較クエリが不正")
        v = {k: a[0] for k, a in params.items()}
        require(v["run"] != v["other"] and re.fullmatch(r"[0-9]{1,3}", v["elapsed"]), "同一runまたは経過日が不正")
        a_path, a, _ = self.server.run(v["run"])
        b_path, b, _ = self.server.run(v["other"])
        require(a["source_kind"] == b["source_kind"] == "land_trial", "比較には land DB が2つ必要")
        with closing(read_db(a_path)) as da, closing(read_db(b_path)) as db:
            self.server.check_identities()
            self.json(compare_runs(da, db, a, b, elapsed=int(v["elapsed"]), group=v["group"], tier=v["tier"]))

    def do_POST(self):
        self.json({"error": "GET 専用"}, 405)


class Server(ThreadingHTTPServer):
    def __init__(self, db, port, compare=None):
        require(0 <= port <= 65535, "port は 0～65535")
        require(not compare or db, "比較には主DBが必要")
        self.db = db.resolve() if db else None
        self.meta = None
        self.image = None
        self.runs = {}
        for candidate in (db, compare):
            if not candidate:
                continue
            path = candidate.resolve()
            identity = file_identity(path)
            with closing(read_db(path)) as connection:
                meta = metadata(connection)
            require(meta["run_id"] not in self.runs, "比較run ID の重複")
            require(digest(IMAGE) == meta["map"]["image_sha256"], "WorldMap.png の SHA256 不一致")
            if meta["source_kind"] == "land_trial":
                current = geography(meta["base_sha"])
                for key in ("positions", "waypoints", "script_sha256", "scene_sha256"):
                    require(current[key] == meta["map"][key], "MAP の地理指紋不一致")
            elif compare:
                raise ValueError("比較には land DB が2つ必要")
            self.runs[meta["run_id"]] = path, meta, identity
            if not self.meta:
                self.meta = meta
                self.image = IMAGE.read_bytes()
        self.check_identities()
        super().__init__(("127.0.0.1", port), Handler)

    def run(self, key):
        require(key in self.runs, "run ID が不正")
        return self.runs[key]

    def check_identities(self):
        if any(file_identity(path) != identity for path, _, identity in self.runs.values()):
            raise OSError("Server DB changed")


def serve(db, port, compare=None, open_browser=False):
    require(not open_browser or db, "ブラウザを開くには既存DBを指定してください")
    with Server(db, port, compare) as server:
        url = f"http://127.0.0.1:{server.server_port}/"
        print(f"{url}  (停止: Ctrl+C)", flush=True)
        if open_browser:
            import webbrowser

            try:
                opened = webbrowser.open(url)
            except (OSError, webbrowser.Error):
                opened = False
            if not opened:
                print("ブラウザを自動起動できません。上記のURLを手動で開いてください。", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
