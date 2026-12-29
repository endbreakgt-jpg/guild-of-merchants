"""Convert D-2b/D-2c observations in source order, one committed day at a time."""
import hashlib
import json
import math
import re

from contract import FLOWS, FUNDS, INDUSTRY, NOMINAL, TIERS, decode, dump, fields, integer, number, pairs, require, sha
from price_adapter import PHASE as CORE_PHASE, PRICE_FIELDS
from run_compare import core_counts

LAND_SCHEMA = 3
PHASE = "after_land_commit"
LAND_DDL = """
PRAGMA user_version = 3;
CREATE TABLE land_day (day INTEGER PRIMARY KEY, core_digest TEXT, body TEXT NOT NULL);
CREATE TABLE land_forecast (day INTEGER, city TEXT, product TEXT, body TEXT NOT NULL,
                            PRIMARY KEY(day,city,product)) WITHOUT ROWID;
CREATE INDEX land_forecast_series ON land_forecast(city,product,day);
CREATE TABLE land_entity (day INTEGER, kind TEXT, id TEXT, city TEXT, product TEXT, body TEXT NOT NULL,
                          PRIMARY KEY(day,kind,id)) WITHOUT ROWID;
CREATE INDEX land_entity_history ON land_entity(kind,id,day);
CREATE INDEX land_entity_pair ON land_entity(day,kind,city,product);
CREATE TABLE land_event (day INTEGER, phase TEXT, sequence INTEGER, type TEXT, actor TEXT, body TEXT NOT NULL,
                         PRIMARY KEY(day,phase,sequence)) WITHOUT ROWID;
CREATE TABLE land_event_ref (kind TEXT, id TEXT, day INTEGER, phase TEXT, sequence INTEGER,
                             PRIMARY KEY(kind,id,day,phase,sequence)) WITHOUT ROWID;
"""
SUMMARY = set("acceptance arrivals counts group market_final profit_actors reasons rejects".split())
DETAIL = set("actors arrivals arrivals_before core events forecast funds_before_land market_final orders rejects search waits warehouse".split())
COMMON = set("core_digest day digest funds ok phase".split())
POLICIES = {"floor_v1", "durable30_v1", "durable90_v1", "reorder_floor_v1", "reorder_lot_v1"}
FORECAST = "P S N T stock incoming_confirmed incoming_provisional incoming_total additional_need exportable_surplus replenishment_target source_protection_target acceptance_target".split()


def account(key, cities, actors):
    kind, ident, pocket = key.split("/")
    if kind in ("city_private", "city_public"):
        require(ident in cities and pocket in (("funds", "treasury") if kind == "city_public" else ("",)), f"口座の都市 ID 不正: {key}")
    elif kind == "npc":
        require(ident in actors and not pocket, f"口座の NPC ID 不正: {key}")
    elif kind == "escrow":
        require(bool(re.fullmatch(r"(?:NPC\d+@\d+|job:[1-9]\d*|warehouse:[1-9]\d*)", ident))
                and pocket in ("goods", "reward", "storage"), f"確保金 ID 不正: {key}")
    else:
        require(kind == "player" and ident == "YOU" and not pocket, f"未対応の口座: {key}")


def event_refs(event):
    refs = set()
    movement = event.get("movement", {})
    for row in (event, event.get("order", {}), movement, *movement.get("jobs", []), event.get("job", {})):
        if not isinstance(row, dict):
            continue
        for key, target in (("order_id", "order"), ("buy_id", "order"), ("sell_id", "order"),
                            ("buy_order_id", "order"), ("sell_order_id", "order"), ("job_id", "job"),
                            ("storage_id", "storage"), ("movement_id", "movement"),
                            ("product", "product"), ("product_id", "product"), ("actor", "actor"),
                            ("src", "city"), ("dst", "city"), ("city", "city"),
                            ("city_id", "city"), ("source_city", "city"), ("destination_city", "city")):
            value = row.get(key)
            if value and type(value) in (int, str):
                refs.add((target, str(value)))
    return refs


class LandAdapter:
    def __init__(self, db, meta, market_adapter):
        self.db, self.meta, self.market_adapter = db, meta, market_adapter
        self.cities, self.products = set(meta["cities"]), market_adapter.normal

    def header(self, row):
        require(row["source_kind"] == "land_trial" and integer(row["observation_schema"]) in (2, 3),
                "未対応の land 観測 schema")
        self.schema = row["observation_schema"]
        self.settings = s = row["settings"]
        self.level = row["level"]
        allowed = {"off", "core", "detail"} | ({"summary"} if self.schema == 3 else set())
        require(self.level in allowed and row["run_kind"] in ("continuous", "restore"), "不正な level/run_kind")
        require(row["units"] == dict(cap="capacity", money="G", qty="product_unit", time="day"), "land 単位不一致")
        self.start = integer(s["start_day"])
        count = integer(row["days"], 1)
        require(count <= 360 and self.start < 999999, "land 日数/日付範囲外")
        self.end = self.start + count
        self.policy = s.get("order_quantity_policy", "floor_v1")
        arrival = s.get("arrival_policy", "policy_default")
        require(self.policy in POLICIES and (self.schema == 3 or self.policy == "floor_v1")
                and (arrival == "policy_default" or (arrival == "legacy_total" and self.policy == "reorder_lot_v1")),
                "発注/ETA 設定不正")
        require(s["land_policy"] in ("observe_v1", "direct_v1", "mixed_relay_v1")
                and s["price_policy"] in ("local_v1", "local_sensitive_v1")
                and s["carrier_cost_policy"] in ("paid_v1", "legacy_exempt_v1")
                and s["reserve"] in ("standard", "low", "high")
                and s["schedule"] in ("phased_v1", "synchronized_v1"), "land 設定不正")
        integer(s["land_seed"])
        require(row["products"] == {p: self.meta["products"][p] for p in self.products} and row["cities"].keys() == self.cities, "商品/都市カタログ不一致")
        for city, item in row["cities"].items():
            local = self.meta["cities"][city]
            require(item["name"] == local["name"] and item["province"] == local["province"], "都市の地理不一致")
        require(row["routes"] == self.meta["routes"], "道路の地理不一致")
        for tag in ("ports", "warehouses"):
            if tag in row:
                expected = {city: {k: v for k, v in item.items() if k != "city_id"}
                            for city, item in self.meta[tag].items()}
                require(row[tag] == expected, f"{tag} の地理不一致")
        require(row["price_parameters"]["policy"] == s["price_policy"]
                and row["price_parameters"]["classes"].keys() == self.products, "価格政策/分類不一致")
        source = sha(row["source_sha"], (40,)) if "source_sha" in row else None
        geo = sha(row["geography_sha256"]) if "geography_sha256" in row else None
        self.initial = row["initial"]
        self.actors = {a["id"] for a in self.initial["actors"]}
        require(len(self.actors) == len(self.initial["actors"])
                and all(re.fullmatch(r"NPC\d+", a) for a in self.actors), "NPC ID 不正または重複")
        self.market, opening_funds = self.checkpoint(self.initial, self.start, 1, first=True)
        self.fund_total = math.fsum(opening_funds.values())
        self.persistent_accounts = {k for k in opening_funds if not k.startswith("escrow/")}
        self.registered = {key: self.start for key in self.market}
        nominal = dict(pairs(row["nominal"], self.cities, set(self.meta["products"])))
        require(len(nominal) == len(self.cities) * len(self.meta["products"]), "定格の都市商品集合不一致")
        for item in nominal.values():
            for value in fields(item, NOMINAL).values():
                number(value)
        self.db.executemany("INSERT INTO nominal VALUES(?,?,?,?,?)", (
            (c, p, int((c, p) in self.market), None, dump(v)) for (c, p), v in nominal.items()))
        self.db.execute("INSERT INTO days VALUES(?,?,?,?,?)", (self.start, 1, None, dump(opening_funds), None))
        availability = dict(markets=self.level != "off", price_formation=self.level in ("core", "detail"),
                            all_actors=self.level in ("core", "detail"), profit_actors=self.schema == 3 and self.level != "off",
                            forecasts=self.level in ("core", "detail"), funds=True, city_detail=self.level in ("core", "detail"),
                            world_group=self.level == "summary", events=self.level in ("core", "detail"),
                            rejection_samples=self.level == "detail")
        core = self.initial["core"]
        self.meta.update(observer_schema=LAND_SCHEMA, adapter_version=3, source_kind="land_trial",
                         source_schema=self.schema, observation_schema=self.schema, checkpoint_schema=self.initial["schema"],
                         source_sha=source, geography_sha256=geo, land_phase=PHASE, price_phase=CORE_PHASE,
                         price_policy=s["price_policy"], price_parameters=row["price_parameters"], price_fingerprint=core["price_fingerprint"],
                         fingerprint=core["fingerprint"], reserve=s["reserve"], schedule=s["schedule"],
                         seed=s["land_seed"], settings=s, settings_source="JSONL header",
                         start=self.start, expected_end=self.end, kind=self.level,
                         detail=self.level in ("core", "detail"), restore=row["run_kind"] == "restore",
                         starting_total_G=self.fund_total, availability=availability, available=[k for k, v in availability.items() if v],
                         units=row["units"], execution=row.get("execution"), quotes=row.get("quotes"))

    def checkpoint(self, cp, day, line, *, first=False):
        s = self.settings
        require(integer(cp["schema"]) == (3 if self.policy == "floor_v1" else 4)
                and cp["phase"] == "complete" and cp["signature"] == self.initial["signature"]
                and cp["seed"] == s["land_seed"] and cp["land_policy"] == s["land_policy"]
                and cp["cost_policy"] == s["carrier_cost_policy"]
                and cp.get("order_quantity_policy", "floor_v1") == self.policy
                and cp.get("arrival_policy", "policy_default") == s.get("arrival_policy", "policy_default"),
                "land checkpoint schema/phase/設定不一致")
        sha(cp["signature"])
        core = cp["core"]
        require(integer(core["day"]) == day and integer(core["start_day"]) == self.start
                and integer(core["schema"]) == 2 and core["profile"] == "economy_v1"
                and all(core[k] == s[k] for k in ("price_policy", "reserve", "schedule"))
                and all(sha(core[k]) == self.initial["core"][k] for k in ("fingerprint", "price_fingerprint")),
                "core checkpoint 日付/指紋/設定不一致")
        stock = dict(pairs(core["stock"], self.cities, self.products))
        mids = dict(pairs(core["price"], self.cities, self.products))
        require(stock.keys() == mids.keys(), "checkpoint 市場/価格集合不一致")
        markets = {}
        for (city, product), item in stock.items():
            markets[city, product] = dict(item, mid=number(mids[city, product]))
            number(item["target"])
            number(item["qty"])
        state = {k: core[k] for k in ("day", "production", "household")}
        self.db.execute("INSERT INTO checkpoints VALUES(?,?,?)", (day, line, dump(state)))
        if first or self.level == "off":
            self.store_markets(day, markets)
        if first or self.level in ("off", "summary"):
            self.entities(day, "actor", cp["actors"], lambda a: (a["id"], a["city"], None), self.actor, replace=True)
            self.store_orders(day, cp["orders"])
            self.store_warehouse(day, cp["warehouse"])
        funds = fields(core["funds"], FUNDS)
        result = {f"city_private/{city}/": number(q) for city, q in fields(funds["private"], self.cities).items()}
        for city, qty in fields(funds["public"], self.cities).items():
            result[f"city_public/{city}/funds"] = number(qty)
            result[f"city_public/{city}/treasury"] = number(funds["treasury"].get(city, 0))
        result["player/YOU/"] = number(funds["player"])
        for actor in cp["actors"]:
            result[f"npc/{actor['id']}/"] = number(actor["cash"])
            custody = actor.get("carrier_job", {})
            for job in custody.get("jobs", [custody] if custody.get("job_id") else []):
                ident = f"job:{job['job_id']}" if "movement_id" in job else f"{actor['id']}@{job['departure_day']}"
                for pocket in ("goods", "reward"):
                    result[f"escrow/{ident}/{pocket}"] = number(job[f"reserved_{pocket}"])
        for entry in cp["warehouse"]["entries"].values():
            result[f"escrow/warehouse:{entry['id']}/storage"] = number(entry["held"])
            if entry["kind"] == "relay":
                job = entry["job"]
                for pocket in ("goods", "reward"):
                    result[f"escrow/job:{job['job_id']}/{pocket}"] = number(job[f"reserved_{pocket}"])
        return markets, result

    def actor(self, row):
        require(row["id"] in self.actors and row["city"] in self.cities
                and type(row["enroute"]) is bool and row.get("dest") in ("", None, *self.cities), "NPC 所在不正")
        if "cargo" in row:
            number(row["cash"])
            cap = number(row["cap"])
            require(row["cargo"].keys() <= self.products
                    and sum(integer(q) * self.meta["products"][pid]["size"] for pid, q in row["cargo"].items()) <= cap,
                    "NPC 貨物/容量不正")
            if row["enroute"]:
                integer(row["arrival_day"])
            job = row.get("carrier_job")
            if job:
                self.movement(job)

    def order(self, row):
        integer(row["order_id"], 1)
        require(row["city_id"] in self.cities and row["product_id"] in self.products
                and row["order_type"] in ("buy", "sell"), "注文参照不正")
        require(integer(row["open_qty"]) <= integer(row["desired_qty"]), "注文数量不正")

    def movement(self, row):
        if "source_city" in row:
            require(row["source_city"] in self.cities and row["destination_city"] in self.cities, "輸送脚の都市参照不正")
        for job in row.get("jobs", [row] if row.get("job_id") else []):
            integer(job["job_id"], 1)
            require(job["product_id"] in self.products and job["source_city"] in self.cities
                    and job["destination_city"] in self.cities, "job 参照不正")
            integer(job["quantity"], 1)
            if "capacity_used" in job:
                number(job["capacity_used"])

    def arrival(self, row):
        require(row["src"] in self.cities and row["dst"] in self.cities and row["product"] in self.products
                and row["kind"] in ("confirmed", "provisional"), "入荷の参照不正")
        integer(row["qty"], 1)
        if row["kind"] == "confirmed":
            integer(row["job_id"], 1)
        for key in ("eta", "earliest_eta"):
            if row.get(key) is not None:
                integer(row[key])
        if row.get("actor"):
            require(row["actor"] in self.actors, "入荷の NPC 参照不正")

    def entities(self, day, kind, rows, keys, validate=None, *, replace=False):
        if replace:
            self.db.execute("DELETE FROM land_entity WHERE day=? AND kind=?", (day, kind))
        for row in rows:
            if validate:
                validate(row)
            ident, city, product = keys(row)
            self.db.execute("INSERT INTO land_entity VALUES(?,?,?,?,?,?)", (day, kind, str(ident), city, product, dump(row)))

    def store_orders(self, day, ledger):
        rows = ledger["orders"]
        for key, row in rows.items():
            require(key == f"{row['city_id']}/{row['product_id']}/{row['order_type']}", "注文キー不一致")
        self.entities(day, "order", rows.values(),
                      lambda a: (a["order_id"], a["city_id"], a["product_id"]), self.order, replace=True)

    def store_warehouse(self, day, ledger):
        self.db.execute("DELETE FROM land_entity WHERE day=? AND kind='storage'", (day,))
        for key, row in ledger["entries"].items():
            city = row.get("city_id", row.get("city"))
            product = row.get("pid", row.get("product_id", row.get("product")))
            require(city in self.cities and product in self.products and str(integer(row["id"], 1)) == key
                    and row["kind"] in ("reservation", "relay"), "倉庫の都市/商品/ID参照不正")
            integer(row["qty"])
            number(row["held"])
            if row["kind"] == "relay":
                self.movement(row["job"])
            self.db.execute("INSERT INTO land_entity VALUES(?,?,?,?,?,?)", (day, "storage", key, city, product, dump(row)))

    def store_markets(self, day, markets):
        self.db.executemany("INSERT INTO market VALUES(?,?,?,?,?)",
                            ((day, c, p, row["qty"], dump(row)) for (c, p), row in markets.items()))

    def funds(self, values):
        require({k for k in values if not k.startswith("escrow/")} == self.persistent_accounts, "常設口座集合不一致")
        for key, value in values.items():
            account(key, self.cities, self.actors)
            number(value)
        require(math.isclose(math.fsum(values.values()), self.fund_total, abs_tol=1e-6, rel_tol=0), "総資金不一致")

    def forecast(self, day, table):
        rows = dict(pairs(table, self.cities, self.products))
        require(len(rows) == len(self.cities) * len(self.products), "forecast の都市商品集合不一致")
        for item in rows.values():
            for key in FORECAST:
                number(item[key])
            for key in ("buy_floor", "sell_floor"):
                integer(item[key])
            require(type(item["registered"]) is bool, "forecast 登録状態の型不正")
            if self.policy != "floor_v1":
                qty = integer(item["buy_qty"])
                comp = item["comparison"]
                require(qty == integer(comp["decision"]["buy_qty"]), "forecast 実希望不一致")
                profile = comp["profile"]
                horizon = integer(profile["horizon"], 1)
                require(integer(profile["day"]) == day, "日付付き forecast の基準日不一致")
                for tag in ("maintenance", "repayment"):
                    for offset, value in profile[tag].items():
                        require(offset.isascii() and offset.isdecimal() and str(int(offset)) == offset
                                and 1 <= int(offset) <= horizon, "日付付き forecast の offset 不正")
                        number(value)
        self.db.executemany("INSERT INTO land_forecast VALUES(?,?,?,?)",
                            ((day, c, p, dump(item)) for (c, p), item in rows.items()))

    def core_day(self, day, line, core):
        require(core["ok"] is True and integer(core["day"]) == day, "輸送前 core 日付/状態不正")
        prices = dict(pairs(core["prices"], self.cities, self.products))
        flows = dict(pairs(core["flows"], self.cities, self.products))
        require(prices.keys() == self.market.keys() == flows.keys(), "輸送前価格/フロー/前日市場集合不一致")
        for key, item in prices.items():
            for column, value in fields(flows[key], FLOWS).items():
                if column == "correction":
                    require(type(value) in (int, float) and abs(value) <= 1e-6, "物量補正の値不正")
                else:
                    number(value)
            for value in fields(item, PRICE_FIELDS).values():
                number(value)
            require(item["bid"] <= item["mid"] <= item["ask"] and item["qty"] == number(flows[key]["closing"])
                    and item["opening_mid"] == self.market[key]["mid"]
                    and math.isclose(number(flows[key]["opening"]), self.market[key]["qty"], abs_tol=1e-9, rel_tol=0),
                    "価格形成の在庫/前日中値/気配不一致")
        self.db.executemany("INSERT INTO price_day VALUES(?,?,?,?,?,?)",
                            ((day, c, p, line, CORE_PHASE, dump(dict(item, flow=flows[c, p]))) for (c, p), item in prices.items()))
        cities = {c: dict(classes={}, lots=[], industry={k: {} for k in ("equipment", *INDUSTRY)},
                          service={}, desired={}, repayment={}) for c in self.cities}
        self.market_adapter.household(core["household"], cities)
        self.market_adapter.industry(core["industry"], day, cities, self.initial["core"])
        for key, (_, _, pid, kind), item in self.market_adapter.keyed(core["service"], 4):
            require(pid in self.products and kind in ("business", "public"), "サービス参照不正")
            require(item["city"] == key.split(":")[0] and item["product"] == pid and item["kind"] == kind, "サービスID不一致")
            for metric in ("used", "desired", "unmet"):
                number(item[metric])
            cities[item["city"]]["service"][key] = item
        self.db.executemany("INSERT INTO city_day VALUES(?,?,?)", ((day, c, dump(item)) for c, item in cities.items()))
        return prices

    def daily(self, row, day, line):
        expected = COMMON
        if self.level == "summary":
            expected = COMMON | SUMMARY
        elif self.level != "off":
            expected = COMMON | DETAIL
            if self.schema == 3:
                expected |= {"profit_actors"}
        fields(row, expected)
        require(integer(row["day"]) == day and row["ok"] is True and row["phase"] == PHASE, "日次の日付/phase/状態不正")
        self.funds(row["funds"])
        core = row.get("core")
        self.db.execute("INSERT INTO days VALUES(?,?,?,?,?)", (
            day, line, sha(row["digest"]), dump(row["funds"]), number(core["max_residual"]) if core else None))
        small = {k: row[k] for k in ("counts", "group", "reasons", "rejects", "search", "waits", "funds_before_land") if k in row}
        for tag in ("counts", "reasons", "rejects"):
            if tag in row:
                for key, count in row[tag].items():
                    require(re.fullmatch(r"[A-Za-z0-9_]+", key) is not None, "観測件数の識別子不正")
                    number(count) if key == "paid_G" and tag == "counts" else integer(count)
        if "group" in row:
            for key, item in row["group"].items():
                group, tier = key.split(":")
                require(group in self.meta["groups"] and tier in TIERS, "summary 群/階層不正")
                require(number(item["unmet"]) <= number(item["desired"]) + 1e-9, "summary 群の未充足不正")
        if core:
            small["derived_counts"] = core_counts(row)
        self.db.execute("INSERT INTO land_day VALUES(?,?,?)", (day, sha(row["core_digest"]), dump(small)))
        prices = self.core_day(day, line, core) if core else None
        if row.get("market_final") is not None:
            market = dict(pairs(row["market_final"], self.cities, self.products))
            require(self.market.keys() <= market.keys(), "前日の登録市場消失")
            for key, item in market.items():
                for tag in ("qty", "target", "mid", "bid", "ask"):
                    number(item[tag])
                new = key not in self.registered
                expected_day = self.registered.setdefault(key, day)
                require(integer(item["registered_day"]) == expected_day and item["bid"] <= item["mid"] <= item["ask"]
                        and (not new or item["mid"] == self.meta["products"][key[1]]["base"]),
                        "市場登録日/気配/初期中値不一致")
                if prices and key in prices:
                    require(all(item[k] == prices[key][k] for k in ("mid", "bid", "ask")), "輸送前後の中値/気配不一致")
            self.store_markets(day, market)
            self.market = market
        if "forecast" in row:
            self.forecast(day, row["forecast"])
            self.store_orders(day, row["orders"])
            self.store_warehouse(day, row["warehouse"])
            self.funds(row["funds_before_land"])
            self.events(day, row["events"])
        if "acceptance" in row:
            self.db.executemany("INSERT INTO land_forecast VALUES(?,?,?,?)", (
                (day, c, p, dump(dict(acceptance_target=number(q))))
                for (c, p), q in pairs(row["acceptance"], self.cities, self.products)))
        for key, kind in (("actors", "actor"), ("profit_actors", "profit_actor")):
            if key in row:
                self.entities(day, kind, row[key], lambda a: (a["id"], a["city"], None), self.actor)
        for kind in ("arrivals_before", "arrivals"):
            if kind in row:
                seen = [a["job_id"] for a in row[kind] if a["kind"] == "confirmed"]
                require(len(seen) == len(set(seen)), "確定入荷 job の重複")
                self.entities(day, kind, row[kind], lambda a: (
                    a["job_id"] if a["kind"] == "confirmed" else f"{a['actor']}:{a['dst']}:{a['product']}",
                    a["dst"], a["product"]), self.arrival)
        self.last_funds = row["funds"]

    def events(self, day, events):
        previous = 0
        samples = 0
        for event in events:
            sequence = integer(event["sequence"], previous + 1)
            previous = sequence
            require(integer(event["day"]) == day and event["phase"] == "land"
                    and re.fullmatch(r"[a-z_]+", event["type"]), "イベントの日付/phase/type 不正")
            samples += event["type"] == "candidate_reject"
            if "movement" in event:
                self.movement(event["movement"])
            if "order" in event:
                self.order(event["order"])
            if "legs" in event:
                for left, right, amount, reason in event["legs"]:
                    require(len(left) == len(right) == 3 and isinstance(reason, str), "決済 legs 型不正")
                    account("/".join(left), self.cities, self.actors)
                    account("/".join(right), self.cities, self.actors)
                    number(amount)
            refs = event_refs(event)
            for kind, ident in refs:
                pool = {"city": self.cities, "actor": self.actors, "product": self.products}.get(kind)
                require(pool is None or ident in pool, f"イベント参照不正: {kind}/{ident}")
            self.db.execute("INSERT INTO land_event VALUES(?,?,?,?,?,?)",
                            (day, event["phase"], sequence, event["type"], event.get("actor"), dump(event)))
            self.db.executemany("INSERT INTO land_event_ref VALUES(?,?,?,?,?)",
                                ((kind, ident, day, event["phase"], sequence) for kind, ident in refs))
        require(samples <= (128 if self.level == "detail" else 0), "候補拒否標本件数不一致")

    def footer(self, row, line):
        fields(row, ("final", "rng", "elapsed_usec"))
        integer(row["rng"])
        integer(row["elapsed_usec"])
        market, funds = self.checkpoint(row["final"], self.end, line)
        if self.level != "off":
            require(market.keys() == self.market.keys() and all(
                all(value[k] == self.market[p][k] for k in ("qty", "target", "mid")) for p, value in market.items()),
                "footer の市場値不一致")
        require(funds == self.last_funds, "footer の資金不一致")
        if self.level in ("core", "detail"):
            final = row["final"]
            for kind, recorded in (
                ("actor", {a["id"]: a for a in final["actors"]}),
                ("order", {str(a["order_id"]): a for a in final["orders"]["orders"].values()}),
                ("storage", final["warehouse"]["entries"]),
            ):
                prior = {key: json.loads(body) for key, body in self.db.execute(
                    "SELECT id,body FROM land_entity WHERE day=? AND kind=?", (self.end, kind))}
                require(prior == recorded, f"footer の {kind} 不一致")


def import_land(adapter, path, allow_partial):
    from importer import source_info, truncated_tail
    checksum = hashlib.sha256()
    footer = None
    last = None
    line = 0
    with path.open("rb") as stream:
        for raw in stream:
            line += 1
            checksum.update(raw)
            try:
                require(footer is None, "footer 後に余分な行")
                row = decode(raw)
                if line == 1:
                    adapter.header(row)
                    last = adapter.start
                elif last < adapter.end:
                    adapter.daily(row, last + 1, line)
                    last += 1
                else:
                    adapter.footer(row, line)
                    footer = row
            except json.JSONDecodeError as error:
                if allow_partial and last is not None and footer is None and truncated_tail(error, raw):
                    break
                raise ValueError(f"{path.name}:{line}: {error}") from error
            except UnicodeDecodeError as error:
                if (allow_partial and last is not None and footer is None and not raw.endswith(b"\n")
                        and error.reason == "unexpected end of data" and error.end == len(raw)):
                    break
                raise ValueError(f"{path.name}:{line}: {error}") from error
            except (ValueError, KeyError, TypeError, AttributeError, OverflowError) as error:
                raise ValueError(f"{path.name}:{line}: {error}") from error
    require(last is not None, "header がありません")
    require(footer is not None or allow_partial, "footer がありません。末尾切断には --allow-partial を明示してください")
    adapter.meta.update(complete=footer is not None, end=last, last_complete_day=last,
                        sources=[source_info(path, checksum.hexdigest(), header_line=1, footer_line=line if footer else None)],
                        footer={k: footer[k] for k in ("rng", "elapsed_usec")} if footer else None)


def apply_land_audit(meta, path):
    from importer import source_info
    data = path.read_bytes()
    report = decode(data)
    require(report["checker"] in ("gom_c02c_d2b_land_check.audit", "gom_c02c_d2c_order_check.audit")
            and report["result"] == "pass" and meta["complete"]
            and sha(report["source_sha256"]) == meta["sources"][0]["sha256"]
            and integer(report["observation_schema"]) == meta["observation_schema"], "land 独立検算報告と原本不一致")
    meta.update(checker="合格（原本 SHA256 と独立監査報告が一致）",
                checker_evidence=source_info(path, hashlib.sha256(data).hexdigest(), checker=report["checker"]))
