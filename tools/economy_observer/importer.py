"""Validate D-1 and D-2a sources and build an atomically published SQLite cache."""
import hashlib
import json
import math
import os
import re
import sqlite3
import tempfile
from contextlib import closing
from pathlib import Path

from contract import (
    AGGREGATES, CLASSES, END, FLOWS, FUNDS, INDUSTRY, LOTS, MAINTENANCE_STATE, NOMINAL,
    PHASES, READABLE_SCHEMAS, SCHEMA, START, TIERS, catalog, csv_rows, decode, digest, dump, fields, integer,
    number, pairs, require, sha,
)

from opportunity_cache import import_opportunity
from land_adapter import LAND_DDL, LandAdapter, apply_land_audit, import_land
from price_adapter import CHECKPOINT_EXTRA, CSV_FIELDS, HEADER_EXTRA, PHASE, PRICE_DDL, PriceAdapter, price_equal

DDL = f"""
PRAGMA user_version = {SCHEMA};
CREATE TABLE metadata (body TEXT NOT NULL);
CREATE TABLE days (day INTEGER PRIMARY KEY, line INTEGER, digest TEXT, funds TEXT NOT NULL, residual REAL);
CREATE TABLE checkpoints (day INTEGER PRIMARY KEY, line INTEGER NOT NULL, body TEXT NOT NULL);
CREATE TABLE nominal (city TEXT, product TEXT, registered INTEGER, price REAL, body TEXT NOT NULL,
                      PRIMARY KEY(city, product)) WITHOUT ROWID;
CREATE TABLE market (day INTEGER, city TEXT, product TEXT, qty REAL NOT NULL, body TEXT NOT NULL,
                     PRIMARY KEY(day, city, product)) WITHOUT ROWID;
CREATE INDEX market_series ON market(city, product, day);
CREATE TABLE city_day (day INTEGER, city TEXT, body TEXT NOT NULL, PRIMARY KEY(day, city)) WITHOUT ROWID;
CREATE INDEX city_series ON city_day(city, day);
CREATE TABLE aggregate (kind TEXT, city TEXT, key TEXT, line INTEGER NOT NULL, body TEXT NOT NULL,
                        PRIMARY KEY(kind, city, key)) WITHOUT ROWID;
""" + PRICE_DDL
CP_KEYS = "day fingerprint funds household price production profile reserve schedule schema start_day stock turn".split()
B_KEYS = ("catalog_fingerprint last_day maintenance policy_id policy_revision profile_id profile_schema "
          "schedule schema_version start_day").split()
C_KEYS = "catalog_fingerprint deferred household_schema last_day policy_id profile_id revision schema_version start_day".split()
HEADER = "initial nominal detail restore products cities routes ports warehouses".split()
DAILY = "day digest funds".split()
DETAIL = "flows industry service household max_residual".split()
FOOTER = "final rng elapsed_usec".split()


def numeric_fields(row, names):
    for value in fields(row, names).values():
        number(value)


class Adapter:
    def __init__(self, db, meta):
        self.db = db
        self.meta = meta
        self.cities = set(meta["cities"])
        self.products = set(meta["products"])
        self.normal = {pid for pid, row in meta["products"].items() if row["initial_flow"] == "A" and pid != "PR081"}
        self.class_keys = {f"{c}:{g}:{t}" for c in self.cities for g in meta["groups"] for t in TIERS}
        self.placements = set(meta["placements"]["base"]) | set(meta["placements"]["processing"])
        self.pricing = None
        self.registered = None
        self.industry_keys = None
        self.previous = None

    def keyed(self, table, labels):
        for key, row in table.items():
            parts = key.split(":")
            require(len(parts) == labels and parts[0] in self.cities and all(parts), f"不正な ID: {key}")
            yield key, parts, row

    def checkpoint(self, cp, day, initial=None):
        fields(cp, CP_KEYS + (CHECKPOINT_EXTRA if self.pricing else []))
        schema = 2 if self.pricing else 1
        require(type(cp["schema"]) is int and cp["schema"] == schema and cp["profile"] == "economy_v1"
                and integer(cp["start_day"]) == START and integer(cp["day"]) == day and integer(cp["turn"]) == 0
                and cp["reserve"] in ("standard", "low", "high")
                and cp["schedule"] in ("phased_v1", "synchronized_v1"), "checkpoint schema/日付/設定不一致")
        sha(cp["fingerprint"])
        funds = fields(cp["funds"], FUNDS)
        for kind in ("public", "private"):
            require(funds[kind].keys() == self.cities, f"不正な口座: {kind}")
            for value in funds[kind].values():
                number(value)
        require(funds["treasury"] == {} and number(funds["player"]) == 500, "D-1 固定口座不一致")
        b = fields(cp["production"], B_KEYS)
        c = fields(cp["household"], C_KEYS)
        for state, version_fields, policy in ((b, ("policy_revision", "profile_schema", "schema_version"), "production_v1"),
                                              (c, ("household_schema", "revision", "schema_version"), "household_v1")):
            sha(state["catalog_fingerprint"])
            require(state["policy_id"] == policy and state["profile_id"] == "economy_v1"
                    and integer(state["last_day"]) == day and integer(state["start_day"]) == START + 1
                    and all(integer(state[k]) == 1 for k in version_fields), "不明な B/C schema")
        require(b["schedule"] == cp["schedule"], "維持スケジュール不一致")
        require(len(b["maintenance"]) == 235, "維持 state 件数不一致")
        for key, parts, row in self.keyed(b["maintenance"], 4):
            fields(row, MAINTENANCE_STATE)
            require(":".join(parts[:2]) in self.placements and parts[2] in self.normal
                    and parts[3] == "maintenance", f"不正な維持 ID: {key}")
            number(row["cycle_fulfilled"])
            number(row["cycle_required"])
            integer(row["next_due_day"], day + 1)
            require(type(row["cycle_started"]) is bool, "cycle_started 型不一致")
        for key, value in c["deferred"].items():
            require(key in self.class_keys, f"不正な延期 ID: {key}")
            number(value)
        stock = dict(pairs(cp["stock"], self.cities, self.normal))
        price = dict(pairs(cp["price"], self.cities, self.normal))
        require(cp["stock"].keys() == cp["price"].keys() == self.cities and
                len(stock) == 738 and stock.keys() == price.keys(), "checkpoint 市場集合不一致")
        for pair, row in stock.items():
            numeric_fields(row, ("qty", "cons", "prod", "target"))
            if not self.pricing:
                require(number(price[pair]) == self.meta["products"][pair[1]]["base"], f"固定価格不一致: {pair}")
        if initial is not None:
            keys = ["fingerprint", "funds", "reserve", "schedule"]
            if not self.pricing:
                keys.append("price")
            require(stock.keys() == self.registered.keys(), "期末市場集合不一致")
            for key in keys:
                require(cp[key] == initial[key], f"期首/期末不一致: {key}")
            require(cp["production"]["maintenance"].keys() == initial["production"]["maintenance"].keys(),
                    "期末維持 ID 不一致")
            for section in ("production", "household"):
                require(cp[section]["catalog_fingerprint"] == initial[section]["catalog_fingerprint"], "期末マスター識別不一致")
            for pair, row in stock.items():
                require(all(row[k] == self.registered[pair][k] for k in ("target", "cons", "prod")),
                        f"期末市場定格不一致: {pair}")
                if self.previous is not None:
                    require(abs(row["qty"] - self.previous[pair]) <= 1e-9, f"期末在庫不一致: {pair}")
        if self.pricing:
            self.pricing.checkpoint(cp, day, stock, price)
        return stock, price

    def header(self, header):
        if "observation_schema" in header:
            fields(header, HEADER + HEADER_EXTRA)
            self.pricing = PriceAdapter(header, self.db, self.meta, self.cities, self.normal)
        else:
            fields(header, HEADER)
        require(all(type(header[k]) is bool for k in ("detail", "restore")), "detail/restore 型不一致")
        require(header["cities"].keys() == self.cities and header["products"].keys() == self.normal and
                len(self.normal) == 82, "都市または通常商品 ID 不一致")
        for pid in self.normal:
            require(header["products"][pid] == self.meta["products"][pid], f"商品マスター不一致: {pid}")
            number(header["products"][pid]["base"])
            integer(header["products"][pid]["size"], 1)
        for cid, row in header["cities"].items():
            expected = self.meta["cities"][cid]
            require(all(row[k] == expected[k] for k in ("name", "province", "rank"))
                    and row["legacy_rank"] == int(expected["legacy_rank"]), f"都市マスター不一致: {cid}")
        routes = {r["route_id"]: r for r in header["routes"]}
        require(len(header["routes"]) == 30 and routes == {r["route_id"]: r for r in self.meta["routes"]},
                "道路マスター不一致")
        for tag in ("ports", "warehouses"):
            require(header[tag].keys() == self.meta[tag].keys(), f"{tag} ID 不一致")
            for cid, row in header[tag].items():
                require(all(row[k] == self.meta[tag][cid][k] for k in row), f"{tag} マスター不一致: {cid}")
        initial = header["initial"]
        for cid, row in header["cities"].items():
            for kind, scale in (("public", 100), ("private", 1000)):
                require(initial["funds"][kind][cid] == row["legacy_rank"] * scale, f"初期固定口座不一致: {cid}")
        stock, price = self.checkpoint(initial, START)
        nominal = dict(pairs(header["nominal"], self.cities, self.products))
        require(len(nominal) == 2232, "定格 2232 行が必要")
        for pair, row in nominal.items():
            numeric_fields(row, NOMINAL)
            expected = pair[1] in self.normal and (row["s"] > 1e-9 or row["i"] + row["b"] + row["p"] > 1e-9 or row["h"] >= .02)
            require((pair in stock) == expected, f"初期市場登録不一致: {pair}")
            if expected:
                require(all(stock[pair][x] == row[y] for x, y in (("target", "target"), ("cons", "h"), ("prod", "base"))),
                        f"定格と stock が不一致: {pair}")
        self.registered = stock
        self.previous = {pair: row["qty"] for pair, row in stock.items()} if header["detail"] else None
        self.db.executemany("INSERT INTO nominal VALUES(?,?,?,?,?)",
                            ((c, p, int((c, p) in stock), price.get((c, p)), dump(row)) for (c, p), row in nominal.items()))
        self.store_checkpoint(initial, stock, 1, store_market=True)
        self.db.execute("INSERT INTO days VALUES(?,?,?,?,?)", (START, 1, None, dump(initial["funds"]), None))
        return initial

    def store_checkpoint(self, cp, stock, line, *, store_market):
        state = {k: v for k, v in cp.items() if k not in ("stock", "price")}
        self.db.execute("INSERT INTO checkpoints VALUES(?,?,?)", (cp["day"], line, dump(state)))
        if store_market:
            self.db.executemany("INSERT INTO market VALUES(?,?,?,?,?)",
                                ((cp["day"], c, p, row["qty"], dump(row)) for (c, p), row in stock.items()))

    def daily(self, row, day, line, initial, full):
        expected = DAILY + (DETAIL if full else [])
        if self.pricing:
            expected += ["phase"] + (["prices"] if full else [])
        fields(row, expected)
        if self.pricing:
            require(row["phase"] == PHASE, "不明な D-2a 日次 phase")
        require(integer(row["day"]) == day, f"Day {day} が必要")
        sha(row["digest"])
        expected_funds = [initial["funds"][key] for key in FUNDS]
        require(isinstance(row["funds"], list) and row["funds"] == expected_funds, "資金順序/固定値不一致")
        for values in row["funds"][:2]:
            for value in values.values():
                number(value)
        number(row["funds"][3])
        self.db.execute("INSERT INTO days VALUES(?,?,?,?,?)",
                        (day, line, row["digest"], dump(dict(zip(FUNDS, row["funds"], strict=True))),
                         number(row["max_residual"]) if full else None))
        if not full:
            return
        flows = dict(pairs(row["flows"], self.cities, self.normal))
        require(flows.keys() == self.registered.keys(), "日次市場集合不一致")
        for pair, flow in flows.items():
            numeric_fields(flow, FLOWS)
            require(abs(flow["opening"] - self.previous[pair]) <= 1e-9, f"日次期首の連続性不一致: {pair}")
        self.previous = {pair: flow["closing"] for pair, flow in flows.items()}
        if self.pricing:
            self.pricing.daily(row, day, line, self.previous, self.registered)
        self.db.executemany("INSERT INTO market VALUES(?,?,?,?,?)",
                            ((day, c, p, r["closing"], dump(r)) for (c, p), r in flows.items()))
        cities = {c: {"classes": {}, "lots": [], "industry": {k: {} for k in ("equipment", *INDUSTRY)},
                      "service": {}, "desired": {}, "repayment": {}} for c in self.cities}
        self.household(row["household"], cities)
        self.industry(row["industry"], day, cities, initial)
        require(len(row["service"]) == 172, "サービス件数不一致")
        for key, (city, _, pid, kind), service in self.keyed(row["service"], 4):
            fields(service, "city product kind desired used unmet".split())
            require((service["city"], service["product"], service["kind"]) == (city, pid, kind)
                    and kind in ("business", "public") and pid in self.normal, f"サービス ID 不一致: {key}")
            for tag in ("desired", "used", "unmet"):
                number(service[tag])
            cities[city]["service"][key] = service
        self.db.executemany("INSERT INTO city_day VALUES(?,?,?)", ((day, c, dump(doc)) for c, doc in cities.items()))

    def household(self, report, cities):
        fields(report, ("classes", "lots", "desired", "repayment"))
        seen = set()
        for record in report["classes"]:
            require(isinstance(record, list) and len(record) == len(CLASSES), "C classes は20列")
            key = record[0]
            require(key in self.class_keys and key not in seen, f"C class ID 不一致/重複: {key}")
            seen.add(key)
            for value in record[1:]:
                number(value)
            _, _, demand, _, normal, substitute, unmet, *_ = record
            require(math.isclose(demand, normal + substitute + unmet, abs_tol=1e-9, rel_tol=0),
                    f"C class 現在充足各列不一致: {key}")
            cities[key.split(":")[0]]["classes"][key] = record[1:]
        require(seen == self.class_keys, "C class 集合不一致")
        seen.clear()
        for record in report["lots"]:
            require(isinstance(record, list) and len(record) == len(LOTS), "C lots は8列")
            city, group, tier, phase, source, target, fulfillment, qty = record
            key = tuple(record[:6])
            require(f"{city}:{group}:{tier}" in self.class_keys and phase in PHASES and source in self.normal
                    and target in self.normal and key not in seen, f"C lot ID 不一致/重複: {key}")
            seen.add(key)
            number(fulfillment)
            number(qty)
            cities[city]["lots"].append(record)
        for tag in ("desired", "repayment"):
            for (city, pid), qty in pairs(report[tag], self.cities, self.products):
                cities[city][tag][pid] = number(qty)

    def industry(self, report, day, cities, initial):
        fields(report, ("day", "ok", "equipment", *INDUSTRY))
        require(integer(report["day"]) == day and report["ok"] is True, "産業レポート日付/状態不正")
        expected = dict(equipment=159, base=84, recipes=97, maintenance=235, supplements=27)
        identity = {k: set(report[k]) for k in expected}
        require(all(len(identity[k]) == n for k, n in expected.items()) and
                identity["maintenance"] == initial["production"]["maintenance"].keys() and
                identity["equipment"] == self.placements and identity["base"] == set(self.meta["placements"]["base"]),
                "産業件数/配置/維持集合不一致")
        if self.industry_keys is None:
            self.industry_keys = identity
        require(identity == self.industry_keys, "日次産業 ID 集合不一致")
        for key, (city, _), value in self.keyed(report["equipment"], 2):
            require(number(value) <= 1, f"設備係数範囲外: {key}")
            cities[city]["industry"]["equipment"][key] = value
        for tag, columns in INDUSTRY.items():
            for key, parts, row in self.keyed(report[tag], {"base": 2, "recipes": 3}.get(tag, 4)):
                placement = ":".join(parts[:2])
                require(placement in identity["equipment"], f"配置 ID 不一致: {key}")
                fields(row, columns.split())
                if tag == "recipes":
                    require(row["product_id"] in self.normal and parts[2].isdigit() and
                            placement in self.meta["placements"]["processing"], f"不正なレシピ: {key}")
                    for pid, flow in row["inputs"].items():
                        require(pid in self.normal, f"不正な原料: {pid}")
                        numeric_fields(flow, "allocated desired nominal unmet unused used".split())
                if tag == "base":
                    for column in ("nominal_outputs", "outputs"):
                        for pid, qty in row[column].items():
                            require(pid in self.normal, f"不正な基礎生産品: {pid}")
                            number(qty)
                if len(parts) == 4:
                    kind = "supplement" if tag == "supplements" else "maintenance"
                    require(parts[2] in self.normal and parts[3] == kind, f"不正な資材 ID: {key}")
                for column, value in row.items():
                    if column == "cycle_started":
                        require(type(value) is bool, "cycle_started 型不一致")
                    elif column == "next_due_day":
                        integer(value, day + 1)
                    elif column not in ("nominal_outputs", "outputs", "inputs", "product_id"):
                        number(value)
                cities[parts[0]]["industry"][tag][key] = row


def source_info(path, sha256, **extra):
    return dict(file=path.name, sha256=sha256, **extra)


def truncated_tail(error, raw):
    """Recognize EOF while reading a value; never ignore newline-terminated corrupt rows."""
    end = error.doc[error.pos:].strip()
    return (not raw.endswith(b"\n") and
            (not end or error.msg.startswith("Unterminated string")
             or (end and any(word.startswith(end) for word in ("true", "false", "null")))
             or bool(re.fullmatch(r"(?:\.\d*|[eE][+-]?\d*)", end))))


def import_raw(adapter, path, allow_partial):
    meta = adapter.meta
    checksum = hashlib.sha256()
    initial = None
    footer = None
    header = None
    last = START
    line = 0
    with path.open("rb") as stream:
        for raw in stream:
            line += 1
            checksum.update(raw)
            try:
                require(footer is None, "footer 後に余分な行")
                row = decode(raw)
                if line == 1:
                    header = row
                    initial = adapter.header(row)
                elif last < END:
                    adapter.daily(row, last + 1, line, initial, header["detail"])
                    last += 1
                else:
                    footer = fields(row, FOOTER)
                    integer(footer["rng"])
                    integer(footer["elapsed_usec"])
                    stock, _ = adapter.checkpoint(footer["final"], END, initial)
                    adapter.store_checkpoint(footer["final"], stock, line, store_market=not header["detail"])
            except json.JSONDecodeError as error:
                if allow_partial and initial is not None and footer is None and truncated_tail(error, raw):
                    break
                raise ValueError(f"{path.name}:{line}: {error}") from error
            except (ValueError, KeyError, TypeError, AttributeError, OverflowError) as error:
                raise ValueError(f"{path.name}:{line}: {error}") from error
    require(initial is not None, "header がありません")
    require(footer is not None or allow_partial, "footer がありません。末尾切断には --allow-partial を明示してください")
    meta.update(kind="full" if header["detail"] else "off", detail=header["detail"], restore=header["restore"],
                complete=footer is not None, start=START, end=last, expected_end=END,
                reserve=initial["reserve"], schedule=initial["schedule"], fingerprint=initial["fingerprint"],
                sources=[source_info(path, checksum.hexdigest(), header_line=1,
                                     footer_line=line if footer else None)],
                available=["nominal", "funds", "digest", "checkpoints"] +
                (["price_checkpoints"] if adapter.pricing else ["fixed_price"]) +
                ((DETAIL + (["prices"] if adapter.pricing else [])) if header["detail"] else []),
                footer={k: footer[k] for k in ("rng", "elapsed_usec")} if footer else None)


def aggregate_row(adapter, kind, given):
    fields(given, AGGREGATES[kind])
    id_fields = {
        "markets": ("city", "product"), "groups": ("city", "group", "tier"),
        "substitutions": tuple(LOTS[:6]), "equipment": ("placement",),
    }[kind]
    row = {key: value if key in id_fields else number(float(value)) for key, value in given.items()}
    key = tuple(row[k] for k in id_fields)
    if kind == "equipment":
        city, separator, site = row["placement"].partition(":")
        require(separator and site and row["placement"] in adapter.placements and 0 <= row["minimum"] <= row["mean"] + 1e-12
                and row["minimum"] <= row["ending"] <= 1 and row["mean"] <= 1 + 1e-12, "配置/設備係数不正")
        return city, site, row
    city = row["city"]
    require(city in adapter.cities, "集計都市 ID 不正")
    if kind == "markets":
        require(row["product"] in adapter.products, "集計商品 ID 不正")
    else:
        require(":".join(key[:3]) in adapter.class_keys, "集計生活群/階層 ID 不正")
        if kind == "substitutions":
            require(row["phase"] in PHASES and {row["source"], row["target"]} <= adapter.normal,
                    "集計代替 phase/商品 ID 不正")
    return city, ":".join(key[1:]), row


def import_aggregate(adapter, directory, label, period, header_path, requested):
    header = None
    sources = []
    initial = None
    if header_path:
        with header_path.open("rb") as stream:
            first_line = stream.readline()
            header = decode(first_line)
            initial = adapter.header(header)
            checksum = hashlib.sha256(first_line)
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                checksum.update(chunk)
        sources.append(source_info(header_path, checksum.hexdigest(), role="header", header_line=1))
        # Aggregate mode exposes only the period, even when header metadata is supplied.
        for table in ("days", "market", "checkpoints", "price_day"):
            adapter.db.execute(f"DELETE FROM {table}")
    source_kind = "d2a" if adapter.pricing else "d1"
    require(requested in (None, source_kind), "集計の入力種別と header が不一致。D-2a は --header が必須です")
    price_path = directory / f"{label}-{period}-prices.csv"
    require(adapter.pricing or not price_path.exists(), "prices.csv があります。D-2a の --format と --header を指定してください")
    if adapter.pricing:
        require(header["detail"], "D-2a 集計には対応する full header が必要です")
        adapter.meta["source_schema"] = "D-2a checker CSV / observation 1 header"
    if header is None:
        adapter.meta["price_policy"] = None
    layouts = AGGREGATES | ({"prices": CSV_FIELDS} if adapter.pricing else {})
    for kind, columns in layouts.items():
        path = directory / f"{label}-{period}-{kind}.csv"
        require(path.is_file(), f"集計{len(layouts)}表が必要です: {path.name}")
        checksum = digest(path)
        count = 0
        for line, given in enumerate(csv_rows(path, columns), 2):
            try:
                if kind == "prices":
                    city, key, row = adapter.pricing.aggregate(given, period, adapter.registered)
                    market = adapter.db.execute("SELECT body FROM aggregate WHERE kind='markets' AND city=? AND key=?",
                                                (city, key)).fetchone()
                    require(market and price_equal(json.loads(market[0])["stock"], row["end_stock"]),
                            f"集計価格と市場の期末在庫が不一致: {city}/{key}")
                else:
                    city, key, row = aggregate_row(adapter, kind, given)
                if kind == "markets":
                    pair = city, key
                    if initial is not None:
                        values = adapter.db.execute("SELECT body FROM nominal WHERE city=? AND product=?", pair).fetchone()
                        nominal = json.loads(values[0])
                        require(all(abs(row[k] - nominal[k]) <= 1e-6 for k in NOMINAL),
                                f"header と集計の定格が不一致: {pair}")
                    else:
                        adapter.db.execute("INSERT INTO nominal VALUES(?,?,NULL,NULL,?)",
                                           (*pair, dump({k: row[k] for k in NOMINAL})))
                adapter.db.execute("INSERT INTO aggregate VALUES(?,?,?,?,?)", (kind, city, key, line, dump(row)))
                count += 1
            except (ValueError, sqlite3.IntegrityError, TypeError) as error:
                raise ValueError(f"{path.name}:{line}: {error}") from error
        require(count == {"markets": 2232, "groups": 1656, "equipment": 159, "prices": 738}.get(kind, count),
                f"集計行数不一致: {path.name}")
        require(digest(path) == checksum, f"変換中に集計ファイルが変更されました: {path.name}")
        sources.append(source_info(path, checksum, table=kind, rows=count))
    adapter.meta.update(kind="aggregate", start=START + 1, end=START + period, period=period, label=label,
                        complete=True, detail=None, restore=header["restore"] if initial else None,
                        reserve=initial["reserve"] if initial else None, schedule=initial["schedule"] if initial else None,
                        fingerprint=initial["fingerprint"] if initial else None, sources=sources,
                        linkage=f"同名・同期間の{len(layouts)}表。由来が同一runかは未確認", available=list(layouts),
                        header_evidence=bool(initial))


def apply_audit(meta, path):
    raw = path.read_bytes()
    evidence = decode(raw)
    variable = meta["source_kind"] == "d2a"
    checker = "gom_c02c_d2a_price_check.check_local" if variable else "gom_c02c_d1_market_check.audit"
    require(evidence["checker"] == checker and evidence["result"] == "pass", "独立検算の報告形式または結果不一致")
    if variable:
        candidates = [record for record in evidence["runs"] if record["policy"] == meta["price_policy"]]
    else:
        candidates = [evidence]
    for candidate in candidates:
        records = {r["file"]: r for r in candidate["sources"]}
        if meta["complete"] and all(records.get(r["file"], {}).get("sha256") == r["sha256"] for r in meta["sources"]):
            break
    else:
        raise ValueError("検算報告と入力 SHA256 または D-2a run の由来が不一致")
    if variable:
        meta["checker"] = "合格（D-2a fullとの状態一致）" if meta["kind"] == "off" else "合格（D-2a 価格・生活の独立監査）"
    else:
        meta["checker"] = "合格（D-1 標準 full/off の独立監査）"
    meta["checker_evidence"] = source_info(path, hashlib.sha256(raw).hexdigest(), checker=checker)
    if meta["kind"] == "aggregate":
        meta["linkage"] = "検算報告の SHA256 と一致する同一run・同期間の集計"
        meta["verified_run_source"] = records[candidate["full_source"]]


def read_db(path):
    connection = sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)
    connection.row_factory = sqlite3.Row
    return connection


def file_identity(path):
    stat = path.stat()
    return stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns


def build(args):
    target = args.db.resolve()
    require(not target.exists() or args.replace, "DB が既に存在します。上書きには --replace が必要です")
    opportunity = getattr(args, "opportunity", None)
    details = getattr(args, "opportunity_details", None)
    require(not details or opportunity, "商機CSVには --opportunity も指定してください")
    inputs = [p for p in (getattr(args, "source", None), getattr(args, "header", None), args.audit_report, opportunity, details) if p]
    if args.command == "aggregate":
        inputs.extend(args.folder / f"{args.label}-{args.period}-{kind}.csv" for kind in (*AGGREGATES, "prices"))
    require(all(not target.exists() or not p.exists() or not target.samefile(p) for p in inputs),
            "入力ファイルを DB で置き換えることはできません")
    previous = file_identity(target) if target.exists() else None
    if previous:
        with closing(read_db(target)) as old:
            version = old.execute("PRAGMA user_version").fetchone()[0]
            require(version in READABLE_SCHEMAS
                    and json.loads(old.execute("SELECT body FROM metadata").fetchone()[0])["observer_schema"] == version,
                    "既存ファイルが observer DB ではありません")
    meta = catalog(args.base_sha)
    meta.update(observer_schema=SCHEMA, adapter_version=2, source_kind="d1", price_policy="closed_fixed", run_id=args.run_id, base_sha=args.base_sha,
                implementation_sha=args.implementation_sha, profile="economy_v1", checker="未確認",
                source_schema="D-1 checkpoint 1 / runner compact v1" if args.command == "import" else "D-1 checker CSV v1",
                classes=CLASSES, lots=LOTS, flow_fields=FLOWS,
                seed=40401 if args.command == "import" or args.header else None,
                settings=dict(finance="finite", external="off", incoming={}, price="fixed", logistics="off")
                if args.command == "import" or args.header else None,
                settings_source="gom_c02c_d1_market_run.gd（定数と明示引数）"
                if args.command == "import" or args.header else None,
                units=dict(qty="個", funds="G", fulfillment="群内充足", nominal="個/日", coefficient="比率"))
    land = False
    if args.command == "import":
        with args.source.open("rb") as source:
            header = decode(source.readline())
        land = isinstance(header, dict) and header.get("source_kind") == "land_trial"
    with tempfile.NamedTemporaryFile(dir=target.parent, prefix=".observer-", suffix=".tmp", delete=False) as stream:
        temp = Path(stream.name)
    try:
        with closing(sqlite3.connect(temp)) as db, db:
            db.executescript(DDL)
            adapter = Adapter(db, meta)
            if land:
                db.executescript(LAND_DDL)
                identity = file_identity(args.source)
                import_land(LandAdapter(db, meta, adapter), args.source, args.allow_partial)
                require(file_identity(args.source) == identity, "変換中に原本が変更されました")
                meta["source_note"] = getattr(args, "source_note", None)
            elif args.command == "import":
                import_raw(adapter, args.source, args.allow_partial)
            else:
                import_aggregate(adapter, args.folder, args.label, args.period, args.header, getattr(args, "format", None))
            if opportunity:
                import_opportunity(db, meta, opportunity, details)
            if args.audit_report:
                audit = apply_land_audit if land else apply_audit
                audit(meta, args.audit_report)
            db.execute("INSERT INTO metadata VALUES(?)", (dump(meta),))
        if previous:
            require(file_identity(target) == previous, "既存DBが変換中に変更されました")
            os.replace(temp, target)
        else:
            os.link(temp, target)
        return {k: v for k, v in meta.items() if k not in ("cities", "products", "map", "groups", "routes", "ports", "warehouses")}
    finally:
        temp.unlink(missing_ok=True)
