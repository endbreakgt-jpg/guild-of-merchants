"""Compare observer caches with D-1 originals, inspect runtime, and exercise rejection cases."""
import argparse
import copy
import http.client
import json
import sqlite3
import tempfile
from collections import Counter, defaultdict
from contextlib import closing
from pathlib import Path
from threading import Thread
from time import perf_counter
from types import SimpleNamespace
from urllib.parse import urlencode

from contract import AGGREGATES, CLASSES, FLOWS, FUNDS, START, csv_rows, digest, dump
from importer import build, read_db
from viewer import Server, metadata


def eq(actual, expected, context=""):
    if actual != expected:
        raise AssertionError(f"{context}: {str(actual)[:300]} != {str(expected)[:300]}")


def flatten(nested):
    return {(cid, pid): row for cid, rows in nested.items() for pid, row in rows.items()}


class Rollup:
    def __init__(self, nominal):
        self.market = {pair: Counter(row) for pair, row in nominal.items()}
        self.groups = defaultdict(Counter)
        self.lots = defaultdict(Counter)
        self.equipment = {}

    def accumulate(self, flows, cities):
        for pair, row in flows.items():
            self.market[pair].update({key: row[key] for key in FLOWS[3:]})
            self.market[pair]["stock"] = row["closing"]
        for city in cities.values():
            for row in city["service"].values():
                self.market[row["city"], row["product"]][row["kind"] + "_unmet"] += row["unmet"]
            for address, values in city["classes"].items():
                c = dict(zip(CLASSES[1:], values, strict=True))
                group = self.groups[tuple(address.split(":"))]
                group.update(desired=c["u"], normal=c["normal"], substitute=c["substituted"], unmet=c["unmet"],
                             repaid=c["repaid"], accrued=c["accrued"], lost=c["lost_current"], decay=c["decay"],
                             discarded=c["discard_open"] + c["discard_close"])
                group["deferred"] = c["closing"]
            for row in city["lots"]:
                self.lots[tuple(row[:6])].update(fulfillment=row[6], quantity=row[7])
            for key, val in city["industry"]["equipment"].items():
                totals = self.equipment.setdefault(key, {"mean": 0, "minimum": 1, "ending": 1})
                totals["mean"] += val
                totals["minimum"] = min(totals["minimum"], val)
                totals["ending"] = val

    def tables(self, period):
        equipment = {(key,): dict(row, mean=row["mean"] / period) for key, row in self.equipment.items()}
        return dict(markets=self.market, groups=self.groups, substitutions=self.lots, equipment=equipment)


def verify_aggregates(source, cache, period, rollup, label="standard"):
    tables = rollup.tables(period)
    counts = {}
    max_error = 0
    with closing(read_db(cache)) as db:
        m = metadata(db)
        eq((m["kind"], m["period"], m["end"]), ("aggregate", period, START + period))
        eq(db.execute("SELECT count(*) FROM days").fetchone()[0], 0)
        for kind, keys in (("markets", 2), ("groups", 3), ("substitutions", 6), ("equipment", 1)):
            file = source / "aggregate" / f"{label}-{period}-{kind}.csv"
            eq(next(s["sha256"] for s in m["sources"] if s.get("table") == kind), digest(file))
            exact = {}
            for row in db.execute("SELECT body,line FROM aggregate WHERE kind=?", (kind,)):
                body = json.loads(row["body"])
                exact[tuple(body[k] for k in AGGREGATES[kind][:keys])] = row["line"], body
            seen = set()
            for line, row in enumerate(csv_rows(file), 2):
                id_fields = AGGREGATES[kind][:keys]
                identity = tuple(row[k] for k in id_fields)
                seen.add(identity)
                cell = {k: v if k in id_fields else float(v) for k, v in row.items()}
                eq(exact[identity], (line, cell), (kind, line))
                expected = tables[kind][identity]
                for name in cell.keys() - set(id_fields):
                    diff = abs(cell[name] - expected.get(name, 0))
                    if diff > 1e-6:
                        raise AssertionError((kind, identity, name, diff))
                    max_error = max(max_error, diff)
            eq(seen, set(exact))
            eq(seen, set(tables[kind]))
            counts[kind] = len(seen)
        eq(db.execute("SELECT count(*) FROM nominal WHERE registered IS NULL").fetchone()[0],
           0 if m["header_evidence"] else 2232)
    return dict(period=period, counts=counts, max_error=max_error)


def verify_raw(source, cache, aggregates=None, *, price_audit=None):
    with closing(read_db(cache)) as db, source.open() as stream:
        meta = metadata(db)
        input_hash = digest(source)
        eq(meta["sources"][0]["sha256"], input_hash)
        eq((meta["start"], meta["end"], meta["complete"]), (119, 479, True))
        header = json.loads(next(stream))
        full = header["detail"]
        eq(meta["kind"], "full" if full else "off")
        nominal = flatten(header["nominal"])
        opening = flatten(header["initial"]["stock"])
        prices = flatten(header["initial"]["price"])
        for row in db.execute("SELECT * FROM nominal"):
            key = row["city"], row["product"]
            eq(json.loads(row["body"]), nominal[key], key)
            eq((row["registered"], row["price"]), (int(key in opening), prices.get(key)))
        eq(db.execute("SELECT count(*) FROM nominal").fetchone()[0], 2232)
        dims = metadata(db)
        eq((len(dims["cities"]), len(dims["routes"]), len(dims["ports"])), (24, 30, 6))
        eq((dims["map"]["width"], dims["map"]["height"]), (8192, 3984))
        eq(dims["map"]["positions"]["RE0001"], [717, 2263])
        eq(dims["map"]["waypoints"], {})
        verify_checkpoint(db, header["initial"], 1, True)
        if price_audit:
            price_audit.header(db, meta, header)
        rollup = Rollup(nominal) if full else None
        reports = []
        for day in range(120, 480):
            original = json.loads(next(stream))
            state = db.execute("SELECT * FROM days WHERE day=?", (day,)).fetchone()
            eq((state["line"], state["digest"], json.loads(state["funds"]), state["residual"]),
               (day - 118, original["digest"], dict(zip(FUNDS, original["funds"], strict=True)), original.get("max_residual")), day)
            market = {(r["city"], r["product"]): (r["qty"], json.loads(r["body"])) for r in
                      db.execute("SELECT city,product,qty,body FROM market WHERE day=?", (day,))}
            cities = {r["city"]: json.loads(r["body"]) for r in db.execute("SELECT city,body FROM city_day WHERE day=?", (day,))}
            if price_audit:
                price_audit.day(db, original, day)
            if not full:
                if day < 479:
                    eq(market, {})
                eq(cities, {})
                continue
            flow = flatten(original["flows"])
            eq(market, {pair: (row["closing"], row) for pair, row in flow.items()}, day)
            household = original["household"]
            eq({k: v for city in cities.values() for k, v in city["classes"].items()},
               {row[0]: row[1:] for row in household["classes"]}, day)
            eq(sorted(r for city in cities.values() for r in city["lots"]), sorted(household["lots"]), day)
            for k in ("desired", "repayment"):
                eq({c: row[k] for c, row in cities.items() if row[k]}, {c: r for c, r in household[k].items() if r}, (day, k))
            for section in ("equipment", "base", "recipes", "maintenance", "supplements"):
                eq({k: v for city in cities.values() for k, v in city["industry"][section].items()},
                   original["industry"][section], (day, section))
            eq({k: v for city in cities.values() for k, v in city["service"].items()}, original["service"], day)
            rollup.accumulate({pair: item[1] for pair, item in market.items()}, cities)
            if aggregates and day in (239, 479):
                period = day - START
                report = verify_aggregates(source.parent, aggregates[period], period, rollup, source.stem)
                if price_audit:
                    report["prices"] = price_audit.aggregate(source.parent, aggregates[period], period, source.stem)
                reports.append(report)
        end = json.loads(next(stream))
        eq(next(stream, None), None)
        verify_checkpoint(db, end["final"], 362, not full)
        if price_audit:
            price_audit.footer(db, end["final"], full)
        eq(db.execute("SELECT count(*) FROM market WHERE day>119").fetchone()[0], 265680 if full else 738)
        public = db.execute("SELECT funds FROM days WHERE day=134").fetchone()[0]
        eq(json.loads(public)["public"]["RE0001"], 500)
        eq(json.loads(public)["private"]["RE0001"], 5000)
        eq(digest(source), input_hash)
        return reports


def verify_checkpoint(db, cp, line, market):
    row = db.execute("SELECT line,body FROM checkpoints WHERE day=?", (cp["day"],)).fetchone()
    eq(row["line"], line)
    eq(json.loads(row["body"]), {k: v for k, v in cp.items() if k not in ("stock", "price")})
    if market:
        eq({(r["city"], r["product"]): json.loads(r["body"]) for r in
            db.execute("SELECT * FROM market WHERE day=?", (cp["day"],))}, flatten(cp["stock"]))


def invalid_cases(source, cache, off_source):
    with closing(read_db(cache)) as db:
        meta = metadata(db)
    with source.open() as stream:
        header = json.loads(next(stream))
        first = json.loads(next(stream))
    args = SimpleNamespace(command="import", run_id="fixture", base_sha=meta["base_sha"],
                           implementation_sha=meta["implementation_sha"], replace=False,
                           allow_partial=True, audit_report=None)
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder)
        args.source = path / "fixture.jsonl"
        args.db = path / "fixture.sqlite"

        def write(records, tail=""):
            args.source.write_text("".join(dump(r) + "\n" for r in records) + tail, encoding="utf-8")

        def reject():
            before = digest(args.source)
            try:
                build(args)
            except (ValueError, sqlite3.Error):
                eq(digest(args.source), before)
                eq(list(path.glob(".observer-*")), [])
                return
            raise AssertionError("不正入力が変換された")

        write([header, first], '{"day":121,"digest":"abcd')
        args.allow_partial = False
        reject()
        args.allow_partial = True
        accepted = build(args)
        eq((accepted["complete"], accepted["end"]), (False, 120))
        old = digest(args.db)
        reject()  # Explicit replace required.
        args.replace = True
        variants = [
            ("unknown schema", lambda h, d: h["initial"].update(schema=2)),
            ("bad id", lambda h, d: d["flows"]["RE0001"].update(PR999=d["flows"]["RE0001"].pop("PR001"))),
            ("negative", lambda h, d: d["flows"]["RE0001"]["PR001"].update(closing=-1)),
            ("extra", lambda h, d: d["flows"]["RE0001"]["PR001"].update(unknown=0)),
            ("missing", lambda h, d: d["flows"]["RE0001"]["PR001"].pop("closing")),
            ("skip", lambda h, d: d.update(day=121)),
            ("bad funds", lambda h, d: d["funds"].reverse()),
            ("short compact", lambda h, d: d["household"]["classes"][0].pop()),
            ("duplicated class", lambda h, d: d["household"]["classes"].append(d["household"]["classes"][0])),
            ("compact order", lambda h, d: d["household"]["classes"][0].__setitem__(4, 0)),
            ("bad industry id", lambda h, d: d["industry"]["equipment"].update(bad=d["industry"]["equipment"].pop("RE0001:ASH"))),
        ]
        for label, modify in variants:
            h, d = copy.deepcopy(header), copy.deepcopy(first)
            modify(h, d)
            write([h, d])
            reject()
            eq(digest(args.db), old, label)
        for tail in ("{garbled}", "{garbled}\n" + dump(first), '{"day":NaN}', '{"day":1e999}',
                     '{"day":120,"day":120}', dump(first), dump(dict(first, day=119))):
            write([header, first], tail)
            reject()
            eq(digest(args.db), old)
        write([header, first])
        new = build(args)
        eq(new["end"], 120)
        off = list(map(json.loads, off_source.read_text(encoding="utf-8").splitlines()))
        footer = off.pop()
        bad_footer = copy.deepcopy(footer)
        bad_footer["final"]["day"] = 478
        write([*off, bad_footer])
        reject()
        write([*off, footer, off[-1]])
        reject()
        write(off, '{"final":')
        result = build(args)
        eq((result["end"], result["complete"]), (479, False))
        args.command, args.folder, args.header, args.period, args.label = "aggregate", path, None, 120, "missing"
        reject()
        # A wrong period or label is not resolved by globbing another set.
        args.label, args.period = "standard", 360
        for kind in AGGREGATES:
            p = source.parent / "aggregate" / f"standard-120-{kind}.csv"
            if p.exists():
                (path / p.name).write_bytes(p.read_bytes())
        reject()


def http_checks(path):
    with closing(read_db(path)) as db:
        meta = metadata(db)
    port = 18766
    with Server(path, port) as server:
        eq(server.server_address, ("127.0.0.1", port))
        thread = Thread(target=server.serve_forever)
        thread.start()
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=10)

        def get(route, status, method="GET", headers=None):
            start = perf_counter()
            conn.request(method, route, headers=headers or {})
            response = conn.getresponse()
            content = response.read()
            eq(response.status, status, route)
            return content, round((perf_counter() - start) * 1000, 2)

        try:
            for route in ("/..%2fREADME.md", "/%2e%2e/contract.py", "/../../project.godot", "/?path=project.godot"):
                get(route, 404)
            get("/api/meta", 405, "POST")
            get("/api/meta", 400, headers={"Host": "example.org"})
            run = dict(run=meta["run_id"], city="RE0001", product="PR001", group="DG01")
            for bad in (dict(day=999), dict(day=120, run="other"), dict(day=120, city="' OR 1=1 --"),
                        dict(day=120, product="../file"), dict(day=120, group="unknown")):
                get("/api/day?" + urlencode(run | bad), 400)
            get("/api/day?" + urlencode(run | {"day": 120}) + "&day=121", 400)
            times = []
            for day in (119, 120, 134, 239, 479):
                raw, millis = get("/api/day?" + urlencode(run | {"day": day}), 200)
                times.append((day, millis, len(raw)))
                data = json.loads(raw)
                eq(data["day"], day)
                chosen = next(r for r in data["markets"] if r["city"] == "RE0001" and r["product"] == "PR001")
                if day in (119, 120):
                    eq(chosen["qty"], 12.6 if day == 119 else 16.4632)
                if day == 134 and meta["source_kind"] == "d1":
                    eq(data["industry"]["maintenance"]["RE0001:B_FOREST:PR016:maintenance"]["unmet"], 0.258333333333333)
            raw, series_ms = get("/api/series?" + urlencode(run | {"placement": "RE0001:B_FOREST"}), 200)
            eq(len(json.loads(raw)), 361)
            return dict(day_ms_bytes=times, series_ms=series_ms, series_bytes=len(raw))
        finally:
            conn.close()
            server.shutdown()
            thread.join()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    args = parser.parse_args()
    p = args.folder
    full, off = p / "full.sqlite", p / "off.sqlite"
    report = verify_raw(p / "standard.jsonl", full, {120: p / "a120.sqlite", 360: p / "a360.sqlite"})
    verify_raw(p / "detail-off.jsonl", off)
    invalid_cases(p / "standard.jsonl", full, p / "detail-off.jsonl")
    print(dump(dict(aggregate=report, api=http_checks(full), sqlite=sqlite3.sqlite_version,
                    bytes={db.name: db.stat().st_size for db in (full, off, p / "a120.sqlite", p / "a360.sqlite")})))


if __name__ == "__main__":
    main()
