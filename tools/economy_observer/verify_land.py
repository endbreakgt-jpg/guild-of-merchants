"""Verify viewer cache fidelity against a land JSONL without using the adapter."""
import argparse
import copy
import json
import sqlite3
import tempfile
from collections import Counter
from contextlib import closing
from pathlib import Path
from types import SimpleNamespace

from contract import digest, dump
from importer import build, read_db
from viewer import metadata

BASE = "53895c518a3e2ca36bb3495a0d97a593fc5a02c7"


def flatten(value):
    return {(city, key): item for city, rows in value.items() for key, item in rows.items()}


def verify(source, database):
    checked = Counter()
    with closing(read_db(database)) as db, source.open(encoding="utf-8") as stream:
        meta = metadata(db)
        assert meta["sources"][0]["sha256"] == digest(source)
        header = json.loads(next(stream))
        assert (meta["source_schema"], meta["level"] if "level" in meta else meta["kind"], meta["settings"]) == (
            header["observation_schema"], header["level"], header["settings"])
        start = header["settings"]["start_day"]
        for day in range(start, meta["end"] + 1):
            row = json.loads(next(stream)) if day > start else None
            stored = {(c, p): json.loads(body) for c, p, body in db.execute(
                "SELECT city,product,body FROM market WHERE day=?", (day,))}
            if row is None:
                cp = header["initial"]["core"]
                mids = flatten(cp["price"])
                assert stored == {pair: dict(item, mid=mids[pair]) for pair, item in flatten(cp["stock"]).items()}
                continue
            assert row["day"] == day
            given = db.execute("SELECT line,digest,funds FROM days WHERE day=?", (day,)).fetchone()
            assert (given[0], given[1], json.loads(given[2])) == (day - start + 1, row["digest"], row["funds"])
            checked["days"] += 1
            day_data = db.execute("SELECT core_digest,body FROM land_day WHERE day=?", (day,)).fetchone()
            assert day_data[0] == row["core_digest"]
            details = json.loads(day_data[1])
            for key in ("counts", "group", "reasons", "rejects", "search", "waits", "funds_before_land"):
                assert details.get(key) == row.get(key), (day, key)
            if "market_final" in row:
                assert stored == flatten(row["market_final"]), day
                checked["markets"] += len(stored)
            elif day < meta["end"] or not meta["complete"]:
                assert not stored, day
            forecasts = {(c, p): json.loads(body) for c, p, body in db.execute(
                "SELECT city,product,body FROM land_forecast WHERE day=?", (day,))}
            assert forecasts == (flatten(row["forecast"]) if "forecast" in row else
                                 {k: {"acceptance_target": v} for k, v in flatten(row.get("acceptance", {})).items()}), day
            checked["forecasts"] += len(forecasts)
            events = [json.loads(r[0]) for r in db.execute("SELECT body FROM land_event WHERE day=? ORDER BY sequence", (day,))]
            assert events == row.get("events", []), day
            checked["events"] += len(events)
            core = row.get("core")
            prices = {(c, p): (line, phase, json.loads(body)) for c, p, line, phase, body in db.execute(
                "SELECT city,product,line,phase,body FROM price_day WHERE day=?", (day,))}
            if core:
                flows = flatten(core["flows"])
                assert prices == {k: (day - start + 1, "after_core_commit", dict(v, flow=flows[k]))
                                  for k, v in flatten(core["prices"]).items()}, day
                stored_classes, stored_industry, stored_service, stored_lots = {}, {}, {}, []
                for city, body in db.execute("SELECT city,body FROM city_day WHERE day=?", (day,)):
                    doc = json.loads(body)
                    stored_classes.update(doc["classes"])
                    stored_service.update(doc["service"])
                    stored_lots.extend(doc["lots"])
                    for key, value in doc["industry"].items():
                        stored_industry.setdefault(key, {}).update(value)
                    for key in ("desired", "repayment"):
                        assert doc[key] == core["household"][key].get(city, {}), (day, city, key)
                assert stored_classes == {r[0]: r[1:] for r in core["household"]["classes"]}, day
                assert Counter(map(tuple, stored_lots)) == Counter(map(tuple, core["household"]["lots"])), day
                assert stored_industry == {k: v for k, v in core["industry"].items() if k not in ("day", "ok")}, day
                assert stored_service == core["service"], day
            else:
                assert not prices, day
            checked["formation_prices"] += len(prices)
            for field, kind, identity in (("actors", "actor", "id"), ("profit_actors", "profit_actor", "id")):
                if field in row:
                    rows = {i: json.loads(b) for i, b in db.execute(
                        "SELECT id,body FROM land_entity WHERE day=? AND kind=?", (day, kind))}
                    assert rows == {r[identity]: r for r in row[field]}, (day, field)
            for field, kind in (("arrivals", "arrivals"), ("arrivals_before", "arrivals_before"),
                                ("orders", "order"), ("warehouse", "storage")):
                if field in row:
                    items = row[field]
                    if isinstance(items, dict):
                        items = items["orders" if field == "orders" else "entries"].values()
                    bodies = [b for (b,) in db.execute("SELECT body FROM land_entity WHERE day=? AND kind=?", (day, kind))]
                    assert Counter(bodies) == Counter(dump(r) for r in items), (day, field)
        if meta["complete"]:
            footer = json.loads(next(stream))
            assert footer["final"]["core"]["day"] == meta["end"] and not stream.readline()
            if header["level"] == "off":
                cp = footer["final"]["core"]
                mids = flatten(cp["price"])
                assert stored == {pair: dict(item, mid=mids[pair]) for pair, item in flatten(cp["stock"]).items()}
    return dict(checked, source_sha256=meta["sources"][0]["sha256"])


def faults(source):
    with source.open(encoding="utf-8") as stream:
        records = [json.loads(line) for line in stream]
    assert len(records) <= 10, "Use a short complete core/detail fixture"
    before = digest(source)
    cases = (
        ("unknown schema", 0, lambda r: r.update(observation_schema=9)),
        ("wrong day", 1, lambda r: r.update(day=r["day"] + 1)),
        ("invalid phase", 1, lambda r: r.update(phase="wrong")),
        ("negative funds", 1, lambda r: r["funds"].update({"player/YOU/": -1})),
        ("missing day field", 1, lambda r: r.pop("events")),
        ("unknown actor city", 1, lambda r: r["actors"][0].update(city="RE9999")),
        ("duplicate actor", 1, lambda r: r["actors"].append(r["actors"][0])),
        ("wrong footer", -1, lambda r: r["final"]["core"].update(day=999)),
        ("wrong final actor", -1, lambda r: r["final"]["actors"][0].update(city="RE9999")),
        ("missing persistent account", 1, lambda r: r["funds"].pop("city_public/RE0001/treasury")),
        ("invalid flow type", 1, lambda r: r["core"]["flows"]["RE0001"]["PR001"].update(base_output=True)),
    )
    with tempfile.TemporaryDirectory() as temporary:
        root = Path(temporary)
        bad = root / "case.jsonl"
        target = root / "case.sqlite"
        options = SimpleNamespace(command="import", source=source, db=target, replace=False, allow_partial=False,
                                  audit_report=None, run_id="case", base_sha=BASE, implementation_sha=BASE)

        def refuse():
            try:
                build(options)
            except (ValueError, sqlite3.Error):
                return
            raise AssertionError("不正入力を受け入れました")

        build(options)
        checksum = digest(target)
        refuse()
        options.source, options.replace = bad, True
        for _, index, change in cases:
            wrong = copy.deepcopy(records)
            change(wrong[index])
            bad.write_text("".join(dump(row) + "\n" for row in wrong), encoding="utf-8")
            refuse()
            assert digest(target) == checksum
        content = "".join(dump(row) + "\n" for row in records)
        bad.write_text(content + "{}\n", encoding="utf-8")
        refuse()
        bad.write_text(content.replace('"ok":true', '"ok":NaN', 1), encoding="utf-8")
        refuse()
        bad.write_text(''.join(dump(row) + "\n" for row in records[:2]) + '{"day":', encoding="utf-8")
        refuse()
        options.allow_partial = True
        assert build(options)["end"] == records[1]["day"]
        bad.write_text(dump(records[0]) + "\n{bad}\n" + dump(records[-1]) + "\n", encoding="utf-8")
        refuse()
        options.db, options.source = source, source
        refuse()
        assert digest(source) == before
        options.db, options.source, options.audit_report = target, source, root / "audit.json"
        evidence = dict(checker="gom_c02c_d2c_order_check.audit", result="pass",
                        observation_schema=records[0]["observation_schema"], source_sha256="0" * 64)
        options.audit_report.write_text(dump(evidence), encoding="utf-8")
        refuse()
        evidence["source_sha256"] = before
        options.audit_report.write_text(dump(evidence), encoding="utf-8")
        assert "合格" in build(options)["checker"]
    return len(cases) + 8


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("db", nargs="?", type=Path)
    parser.add_argument("--faults", action="store_true")
    args = parser.parse_args()
    if args.db:
        print(dump(verify(args.source, args.db)))
    if args.faults:
        print(f"{faults(args.source)} ケースの境界検証 OK")


if __name__ == "__main__":
    main()
