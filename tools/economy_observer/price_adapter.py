"""D-2a price source contract. This adapter records outcomes from the runner."""
import json
import math

from contract import START, dump, fields, integer, number, pairs, require

HEADER_EXTRA = "observation_schema profile seed start_day price_policy price_parameters".split()
CHECKPOINT_EXTRA = "price_policy price_fingerprint price_state".split()
PHASE = "after_core_commit"
PRICE_FIELDS = "opening_mid mid local_target bid ask target qty ema shortage spread".split()
CSV_FIELDS = ("city product price_class empty_days surplus_days floor_target_days max_daily_move_pct_base "
              "end_mid_ratio end_stock end_ema target_units end_floor_target end_empty").split()
# Godot 4.3 JSON.stringify(parameters, "", true, true), with the full class map.
POLICIES = {
    "local_v1": (.25, "eaafd0db4f2a6cb3431311c26e1cc43643496d51578feb993c6430d03c34c564"),
    "local_sensitive_v1": (.75, "84bf24e53ef5fb7a8cdce220f965db577d4c0590a0fd891a84a038704fc596d8"),
}
ALPHA = dict(fresh=.40, food=.15, textile=.08, metal=.03, spice_dye=.05, other=.10)
LIMITS = dict(history_length=60, min_ratio=.5, max_ratio=2, ema_alpha=.3, base_spread=.10,
              shortage_spread=.10, min_spread=.04, max_spread=.30)
MEMBERS = {
    "fresh": "004 005 017 023 043 044 045 046 047 048 071",
    "food": "003 006 008 011 022 024 025 037 038 042 049 050 064 072 083",
    "textile": "027 028 029 035 075 087",
    "metal": "019 020 036 052 055 056 069 078",
    "spice_dye": "026 033",
    "other": "001 002 007 009 010 012 013 014 015 016 018 021 030 031 032 034 039 040 041 051 053 "
             "054 057 058 059 060 061 062 063 065 067 068 073 074 076 077 079 082 084 088",
}
CLASSES = {f"PR{suffix}": name for name, members in MEMBERS.items() for suffix in members.split()}

PRICE_DDL = """
CREATE TABLE price_day (day INTEGER, city TEXT, product TEXT, line INTEGER NOT NULL,
                        phase TEXT NOT NULL, body TEXT NOT NULL,
                        PRIMARY KEY(day, city, product)) WITHOUT ROWID;
CREATE INDEX price_series ON price_day(city, product, day);
"""


def price_equal(a, b):
    return math.isclose(a, b, abs_tol=1e-9, rel_tol=0)


def price_range(value, base, pair):
    require(.5 * base - 1e-12 <= number(value) <= 2 * base + 1e-12, f"価格範囲不一致: {pair}")


class PriceAdapter:
    def __init__(self, header, db, meta, cities, normal):
        policy = header["price_policy"]
        require(policy in POLICIES and header["profile"] == "economy_v1"
                and integer(header["observation_schema"]) == 1 and integer(header["seed"]) == 40401
                and integer(header["start_day"]) == START, "未対応の D-2a schema/価格政策/実行条件")
        self.db, self.meta, self.cities, self.normal = db, meta, cities, normal
        self.policy = policy
        k, self.fingerprint = POLICIES[policy]
        parameters = header["price_parameters"]
        expected = dict(policy=policy, k=k, classes=CLASSES, alpha=ALPHA, **LIMITS)
        fields(parameters, expected)
        require(parameters == expected and CLASSES.keys() == normal
                and integer(parameters["history_length"]) == 60, "D-2a 価格係数または82商品分類が不一致")
        for key in (LIMITS.keys() - {"history_length"}) | {"k"}:
            number(parameters[key])
        for value in parameters["alpha"].values():
            number(value)
        self.previous = None
        self.last = None
        meta.update(source_kind="d2a", source_schema="D-2a observation 1 / checkpoint 2",
                    observation_schema=1, price_policy=policy, price_parameters=parameters,
                    price_fingerprint=self.fingerprint, seed=header["seed"], price_phase=PHASE,
                    settings_source="gom_c02c_d2a_price_run.gd / JSONL header")
        meta["settings"]["price"] = policy

    def base(self, pair):
        return self.meta["products"][pair[1]]["base"]

    def checkpoint(self, cp, day, stock, prices):
        require(cp["price_policy"] == self.policy and cp["price_fingerprint"] == self.fingerprint
                and cp["reserve"] == "standard" and cp["schedule"] == "phased_v1",
                "D-2a 政策指紋または実行条件不一致")
        state = fields(cp["price_state"], ("day", "rows"))
        require(integer(state["day"]) == day and state["rows"].keys() == self.cities, "価格state日付/都市不一致")
        states = dict(pairs(state["rows"], self.cities, self.normal))
        require(states.keys() == stock.keys(), "価格state登録集合不一致")
        dates = {str(date) for date in range(max(START, day - LIMITS["history_length"] + 1), day + 1)}
        observed = {}
        for pair, row in states.items():
            fields(row, ("ema", "history"))
            require(number(row["ema"]) <= 1, f"EMA範囲不一致: {pair}")
            hist = fields(row["history"], dates)
            base = self.base(pair)
            for value in hist.values():
                price_range(value, base, pair)
            require(hist[str(day)] == number(prices[pair]), f"価格state最新中値不一致: {pair}")
            if day == START:
                market = stock[pair]
                target, qty = market["target"], market["qty"]
                initial_ema = max(0, 1 - qty / target) if target else 0
                require(prices[pair] == base and price_equal(row["ema"], initial_ema), f"初期価格/EMA不一致: {pair}")
            item = dict(mid=prices[pair], ema=row["ema"])
            if day == START:
                spread = max(LIMITS["min_spread"],
                             min(LIMITS["max_spread"], LIMITS["base_spread"] + LIMITS["shortage_spread"] * row["ema"]))
                item.update(spread=spread, bid=max(1, base * (1 - spread / 2)), ask=max(1, base * (1 + spread / 2)))
            observed[pair] = item
        if day == START:
            self.previous = prices
        if self.last is not None:
            for pair, item in observed.items():
                require(all(item[k] == self.last[pair][k] for k in item), f"末日の価格・EMAが不一致: {pair}")
            history = {}
            for date, city, pid, body in self.db.execute(
                    "SELECT day,city,product,body FROM price_day WHERE day>=?", (day - LIMITS["history_length"] + 1,)):
                history.setdefault((city, pid), {})[str(date)] = json.loads(body)["mid"]
            require(all(states[pair]["history"] == history[pair] for pair in states), "末日の中値履歴が日次行と不一致")
        else:
            self.store(day, 1 if day == START else cp["day"] - START + 2,
                       "initial_checkpoint" if day == START else "final_checkpoint", observed)

    def daily(self, receipt, day, line, closing, registered):
        require(receipt["prices"].keys() == self.cities, "日次価格の都市集合不一致")
        rows = dict(pairs(receipt["prices"], self.cities, self.normal))
        require(rows.keys() == registered.keys(), "日次価格と市場集合不一致")
        for pair, row in rows.items():
            for value in fields(row, PRICE_FIELDS).values():
                number(value)
            base = self.base(pair)
            for key in ("opening_mid", "mid", "local_target"):
                price_range(row[key], base, pair)
            require(row["opening_mid"] == self.previous[pair] and row["target"] == registered[pair]["target"]
                    and row["qty"] == closing[pair], f"価格入力/在庫/期首値不一致: {pair}")
            require(0 <= row["ema"] <= 1 and 0 <= row["shortage"] <= 1
                    and LIMITS["min_spread"] <= row["spread"] <= LIMITS["max_spread"]
                    and 1 <= row["bid"] <= row["mid"] <= row["ask"], f"EMA/スプレッド/気配値範囲不一致: {pair}")
        self.store(day, line, PHASE, rows)
        self.previous = {pair: row["mid"] for pair, row in rows.items()}
        self.last = rows

    def store(self, day, line, phase, rows):
        self.db.executemany("INSERT INTO price_day VALUES(?,?,?,?,?,?)",
                            ((day, c, p, line, phase, dump(row)) for (c, p), row in rows.items()))

    def aggregate(self, given, period, registered):
        fields(given, CSV_FIELDS)
        pair = given["city"], given["product"]
        require(pair in registered and given["price_class"] == CLASSES[pair[1]], f"集計価格ID/分類不一致: {pair}")
        row = {**given}
        for key in CSV_FIELDS[3:]:
            if key in ("empty_days", "surplus_days", "floor_target_days", "end_floor_target", "end_empty"):
                max_count = 1 if key.startswith("end_") else period
                row[key] = integer(int(row[key]))
                require(row[key] <= max_count, f"集計日数/フラグ範囲外: {pair} {key}")
            else:
                row[key] = number(float(row[key]))
        require(.5 - 1e-12 <= row["end_mid_ratio"] <= 2 + 1e-12 and 0 <= row["end_ema"] <= 1
                and price_equal(row["target_units"], registered[pair]["target"]), f"集計比率/目標値不一致: {pair}")
        require(row["end_empty"] == int(row["end_stock"] <= 1e-9)
                and row["end_empty"] <= row["empty_days"] and row["end_floor_target"] <= row["floor_target_days"],
                f"集計日数/フラグ不一致: {pair}")
        return pair[0], pair[1], row
