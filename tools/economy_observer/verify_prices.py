"""Check O-1a caches and endpoints against real D-2a and retained O-0 data."""
import argparse
import copy
import json
import shutil
import sqlite3
import tempfile
from collections import Counter
from contextlib import closing
from pathlib import Path
from types import SimpleNamespace

from contract import END, START, csv_rows, digest, dump
from importer import build, read_db
from verify import eq, flatten, http_checks, verify_raw
from viewer import metadata, series, snapshot


class PriceAudit:
    def __init__(self):
        self.stats = {}
        self.observations = {}
        self.floor_boundary_days = Counter()
        self.floor_boundary = {}

    def header(self, db, meta, header):
        eq(meta["source_kind"], "d2a")
        eq(meta["price_parameters"], header["price_parameters"])
        eq(meta["price_fingerprint"], header["initial"]["price_fingerprint"])
        eq(meta["seed"], header["seed"])
        self.classes = header["price_parameters"]["classes"]
        self.floor_threshold = 1 + .5 / header["price_parameters"]["k"]
        self.bases = {pid: row["base"] for pid, row in header["products"].items()}
        self.checkpoint(db, header["initial"], 1, "initial_checkpoint")

    def checkpoint(self, db, cp, line, phase):
        prices = flatten(cp["price"])
        expected = {(city, pid): {"mid": prices[city, pid], "ema": row["ema"]}
                    for (city, pid), row in flatten(cp["price_state"]["rows"]).items()}
        if phase == "initial_checkpoint":
            for (_, pid), item in expected.items():
                width = .1 + .1 * item["ema"]
                item.update(spread=width, bid=max(1, self.bases[pid] * (1 - width / 2)),
                            ask=max(1, self.bases[pid] * (1 + width / 2)))
        actual = self.rows(db, cp["day"], phase, line)
        eq(actual, expected, phase)

    def rows(self, db, day, phase, line):
        output = {}
        for city, pid, given_line, given_phase, body in db.execute(
                "SELECT city,product,line,phase,body FROM price_day WHERE day=?", (day,)):
            eq((given_line, given_phase), (line, phase))
            output[city, pid] = json.loads(body)
        return output

    def day(self, db, original, day):
        eq(original["phase"], "after_core_commit")
        if "prices" not in original:
            if day < END:
                eq(self.rows(db, day, original["phase"], day - 118), {})
            return
        actual = self.rows(db, day, original["phase"], day - 118)
        eq(actual, flatten(original["prices"]), day)
        for pair, row in actual.items():
            group = self.stats.setdefault(pair, dict(empty_days=0, surplus_days=0, floor_target_days=0,
                                                      max_daily_move_pct_base=0))
            base = self.bases[pair[1]]
            empty = int(row["qty"] <= 1e-9)
            floor = int(row["local_target"] == base * .5)
            boundary = row["target"] > 0 and abs(row["qty"] / row["target"] - self.floor_threshold) <= 1e-12
            self.floor_boundary[pair] = boundary
            self.floor_boundary_days[pair] += int(boundary)
            group["empty_days"] += empty
            group["surplus_days"] += int(row["qty"] > row["target"] + 1e-9)
            group["floor_target_days"] += floor
            group["max_daily_move_pct_base"] = max(group["max_daily_move_pct_base"],
                                                  100 * abs(row["mid"] - row["opening_mid"]) / base)
            group.update(end_mid_ratio=row["mid"] / base, end_stock=row["qty"], end_ema=row["ema"],
                         target_units=row["target"], end_floor_target=floor, end_empty=empty)
        if day in (120, 121, 239, 479):
            self.observations[day] = {pair: actual[pair] for pair in (("RE0010", "PR083"), ("RE0024", "PR083"))}

    def footer(self, db, cp, full):
        expected = 265680 + 738 if full else 1476
        eq(db.execute("SELECT count(*) FROM price_day").fetchone()[0], expected)
        if not full:
            self.checkpoint(db, cp, 362, "final_checkpoint")
            return
        for pair, row in flatten(cp["price_state"]["rows"]).items():
            values = {str(day): json.loads(body)["mid"] for day, body in db.execute(
                "SELECT day,body FROM price_day WHERE city=? AND product=? AND day>=420", pair)}
            eq(row["history"], values, pair)

    def aggregate(self, source, cache, period, label):
        raw = source / "aggregate" / f"{label}-{period}-prices.csv"
        with closing(read_db(cache)) as db:
            m = metadata(db)
            eq(next(s["sha256"] for s in m["sources"] if s.get("table") == "prices"), digest(raw))
            exact = {(row["city"], row["key"]): (row["line"], json.loads(row["body"])) for row in db.execute(
                "SELECT city,key,line,body FROM aggregate WHERE kind='prices'")}
            seen = set()
            error = 0.0
            floor_diffs = Counter()
            for line, given in enumerate(csv_rows(raw), 2):
                pair = given["city"], given["product"]
                seen.add(pair)
                values = {k: v if k in ("city", "product", "price_class") else float(v) for k, v in given.items()}
                eq(exact[pair], (line, values))
                eq(values["price_class"], self.classes[pair[1]])
                for key, expected in self.stats[pair].items():
                    diff = abs(values[key] - expected)
                    if key in ("floor_target_days", "end_floor_target") and diff:
                        # A 15-digit raw quantity can land on the threshold while the checker
                        # uses binary Float64 sums and the independent nominal target.
                        candidates = self.floor_boundary_days[pair] if key == "floor_target_days" else self.floor_boundary[pair]
                        if diff <= candidates:
                            floor_diffs[key] += 1
                            continue
                    error = max(error, diff)
            eq(seen, set(exact))
            eq(len(seen), 738)
            if error > 1e-6:
                raise AssertionError((raw.name, error))
            return dict(count=len(seen), max_error=error, rounding_boundaries=dict(floor_diffs))


def selected(view, city, product):
    return next(row for row in view["markets"] if (row["city"], row["product"]) == (city, product))


def api_checks(folder, audit, policy):
    path = folder / f"{policy}.sqlite"
    values = {}
    with closing(read_db(path)) as db:
        m = metadata(db)
        for day, markets in audit.observations.items():
            for (city, product), raw in markets.items():
                view = snapshot(db, m, day, city, product, "DG01")
                row = selected(view, city, product)
                eq(row["qty"], raw["qty"])
                eq(row["price_info"]["pricing_qty"], raw["qty"])
                eq({k: row["price_info"][k] for k in raw}, raw)
                values[f"{day}/{city}"] = [raw["opening_mid"], raw["mid"], raw["qty"]]
        points = series(db, m, "RE0010", "PR083", "DG01", "")
        eq(len(points), 361)
        for day in audit.observations:
            eq(points[day - START]["mid"], audit.observations[day]["RE0010", "PR083"]["mid"])
        if policy == "local":
            eq(values["479/RE0010"][1:], [7, 256.807261382848])
            eq(values["479/RE0024"][1], 17.5)
    for period in (120, 360):
        with closing(read_db(folder / f"{policy}-{period}.sqlite")) as db:
            m = metadata(db)
            view = snapshot(db, m, m["end"], "RE0010", "PR083", "DG01")
            price = selected(view, "RE0010", "PR083")["price_info"]
            eq(price["mid"], price["ratio"] * price["base"])
            eq(price["phase"], "aggregate")
            eq(price.get("bid"), None)
            eq(price.get("opening_mid"), None)
            eq(series(db, m, "RE0010", "PR083", "DG01", ""), [])
    return values


def verify_off_api(path):
    with closing(read_db(path)) as db:
        m = metadata(db)
        points = series(db, m, "RE0010", "PR083", "DG01", "")
        eq([r["day"] for r in points if r["mid"] is not None], [119, 479])
        eq([r["day"] for r in points if r["qty"] is not None], [119, 479])
        initial, missing, final = [selected(snapshot(db, m, day, "RE0010", "PR083", "DG01"),
                                            "RE0010", "PR083") for day in (119, 134, 479)]
        eq(initial["price_info"]["mid"], 14)
        eq(initial["price_info"]["phase"], "initial_checkpoint")
        for key in ("mid", "opening_mid", "ema", "bid", "ask"):
            eq(missing["price_info"].get(key), None)
        eq(final["price_info"]["mid"], 7)
        eq(final["price_info"]["phase"], "final_checkpoint")
        eq(final["price_info"].get("bid"), None)


def rejection_cases(folder):
    with (folder / "local.jsonl").open() as stream:
        header, day = json.loads(next(stream)), json.loads(next(stream))
    off = list(map(json.loads, (folder / "off.jsonl").read_text().splitlines()))
    with tempfile.TemporaryDirectory() as directory:
        folder_temp = Path(directory)
        source = folder_temp / "fixture.jsonl"
        db = folder_temp / "fixture.sqlite"
        args = SimpleNamespace(source=source, db=db, command="import", run_id="fixture", allow_partial=True,
                               replace=False, base_sha="0" * 40, implementation_sha="0" * 40, audit_report=None)

        def write(records, tail=""):
            source.write_text("".join(dump(r) + "\n" for r in records) + tail, encoding="utf-8")

        def rejected():
            before = digest(source), digest(db)
            try:
                build(args)
            except (ValueError, sqlite3.IntegrityError):
                eq((digest(source), digest(db)), before)
                eq(list(folder_temp.glob(".observer-*")), [])
                return
            raise AssertionError("不正入力が変換された")

        write([header, day], '{"day":121,"prices":')
        partial = build(args)
        eq((partial["end"], partial["complete"]), (120, False))
        args.replace = True
        args.allow_partial = False
        rejected()
        args.allow_partial = True
        variants = (
            (0, lambda r: r.update(observation_schema=2)),
            (0, lambda r: r.update(price_policy="other")),
            (0, lambda r: r["price_parameters"]["classes"].update(PR001="food")),
            (0, lambda r: r["initial"].update(price_fingerprint="0" * 64)),
            (1, lambda r: r.update(phase="after_transport")),
            (1, lambda r: r.update(day=121)),
            (1, lambda r: r["prices"]["RE0001"].pop("PR001")),
            (1, lambda r: r["prices"]["RE0001"]["PR001"].update(ema=2)),
            (1, lambda r: r["prices"]["RE0001"]["PR001"].update(bid=-1)),
            (1, lambda r: r["prices"]["RE0001"]["PR001"].update(spread=.5)),
            (1, lambda r: r["prices"]["RE0001"]["PR001"].update(opening_mid=11)),
            (1, lambda r: r["prices"]["RE0001"]["PR001"].update(qty=999)),
        )
        for index, modify in variants:
            records = copy.deepcopy([header, day])
            modify(records[index])
            write(records)
            rejected()
        for tail in ('{"day":NaN}\n', "broken\n" + dump(day)):
            write([header, day], tail)
            rejected()
        price_state = off[-1]["final"]["price_state"]["rows"]["RE0001"]["PR001"]
        del price_state["history"]["420"]
        write(off)
        rejected()
        price_state["history"]["420"] = 5
        price_state["history"]["479"] = 999
        write(off)
        rejected()
        shutil.copytree(folder / "aggregate", folder_temp / "aggregate")
        args.command, args.header, args.folder, args.label, args.period, args.format = (
            "aggregate", folder / "local.jsonl", folder_temp / "aggregate", "local", 120, "d2a")
        prices = args.folder / "local-120-prices.csv"
        sensitive = args.folder / "sensitive-120-prices.csv"
        shutil.copyfile(sensitive, prices)
        rejected()
        prices.unlink()
        rejected()
        args.header = None
        rejected()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="D-2a raw、集計、キャッシュ")
    parser.add_argument("--d1", type=Path, required=True, help="verify.py で使う D-1 raw と旧schema1 DB")
    args = parser.parse_args()
    folder = args.folder
    report = {}
    for label in ("local", "sensitive"):
        audit = PriceAudit()
        aggregates = {period: folder / f"{label}-{period}.sqlite" for period in (120, 360)}
        report[label] = verify_raw(folder / f"{label}.jsonl", folder / f"{label}.sqlite", aggregates, price_audit=audit)
        report[label + "_values"] = api_checks(folder, audit, label)
    verify_raw(folder / "off.jsonl", folder / "off.sqlite", price_audit=PriceAudit())
    verify_off_api(folder / "off.sqlite")
    before = {p: digest(p) for p in (args.d1 / name for name in ("full.sqlite", "off.sqlite", "a120.sqlite", "a360.sqlite"))}
    verify_raw(args.d1 / "standard.jsonl", args.d1 / "full.sqlite",
               {120: args.d1 / "a120.sqlite", 360: args.d1 / "a360.sqlite"})
    verify_raw(args.d1 / "detail-off.jsonl", args.d1 / "off.sqlite")
    for path, sha in before.items():
        with closing(read_db(path)) as db:
            m = metadata(db)
            eq(m["observer_schema"], 1)
            point = selected(snapshot(db, m, m["end"], "RE0001", "PR001", "DG01"), "RE0001", "PR001")
            eq(point["price"], 10 if point["registered"] else None)
        eq(digest(path), sha)
    rejection_cases(folder)
    report["http"] = http_checks(folder / "local.sqlite")
    report["sqlite"] = sqlite3.sqlite_version
    report["sizes"] = {p.name: p.stat().st_size for p in sorted(folder.glob("*.sqlite"))}
    print(dump(report))


if __name__ == "__main__":
    main()
