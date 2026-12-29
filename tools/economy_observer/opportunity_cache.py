"""Evidence packaging and read-only import for the existing opportunity checker."""
import argparse
import hashlib
from contextlib import nullcontext
from pathlib import Path

from contract import ROOT, csv_rows, decode, digest, dump, integer, number, require, sha

CHECKER = ROOT / "others/tests/gom_c02c_d2c_opportunity.py"
BANDS = {f"{area}/{method}" for area in ("national", "Pilton")
         for method in ("current_500", "delayed_500", "npc_200")}
DETAIL_COLUMNS = ("day region comparison src dst product arrival_day qty ask departure_bid cost "
                  "expected_G expected_G_per_day arrival_status sold unsold unsold_cost_G cash_G complete_G").split()


def package(source, output, details=None):
    import sys
    from importlib import import_module

    sys.path.insert(0, str(CHECKER.parent))
    analyze = import_module(CHECKER.stem).analyze
    targets = [output] + ([details] if details else [])
    require(all(not p.exists() and p.resolve() != source.resolve() for p in targets)
            and len({p.resolve() for p in targets}) == len(targets), "新規の別出力先を指定してください")
    with source.open("rb") as stream:
        header = decode(stream.readline())
    require(header["source_kind"] == "land_trial" and header["level"] != "off", "商機分析には市場記録が必要")
    original = digest(source)
    created = []
    try:
        with (details.open("x", encoding="utf-8", newline="") if details else nullcontext()) as csv_stream:
            if details:
                created.append(details)
            summary = analyze(source, details=csv_stream)
        require(digest(source) == original, "分析中に原本が変更されました")
        start = header["settings"]["start_day"]
        evidence = dict(format=1, checker=CHECKER.name, checker_sha256=digest(CHECKER), source_sha256=original,
                        observation_schema=header["observation_schema"], start=start, end=start + header["days"],
                        summary=summary, details_sha256=digest(details) if details else None)
        with output.open("x", encoding="utf-8") as stream:
            created.append(output)
            stream.write(dump(evidence) + "\n")
    except BaseException:
        for path in created:
            path.unlink()
        raise


def import_opportunity(db, meta, evidence, details):
    raw = evidence.read_bytes()
    report = decode(raw)
    require(meta["source_kind"] == "land_trial" and meta["complete"] and meta["kind"] != "off",
            "商機入力には完全な land 市場記録が必要")
    require(report["format"] == 1 and report["checker"] == CHECKER.name
            and sha(report["checker_sha256"]) == digest(CHECKER)
            and sha(report["source_sha256"]) == meta["sources"][0]["sha256"]
            and all(integer(report[k]) == meta[k] for k in ("observation_schema", "start", "end")),
            "商機報告の分析器・原本・期間が不一致")
    summary = report["summary"]
    require(summary.keys() == BANDS, "商機集計の範囲/比較条件が不一致")
    for band in summary.values():
        for value in band.values():
            number(value)
    if details:
        require(sha(report["details_sha256"]) == digest(details), "商機CSVの SHA256 が不一致")
        db.execute("""CREATE TABLE land_opportunity (
            day INTEGER, product TEXT, sequence INTEGER, body TEXT NOT NULL, PRIMARY KEY(day, product, sequence)) WITHOUT ROWID""")
        directions = {pair for r in meta["routes"] for pair in ((r["from"], r["to"]), (r["to"], r["from"]))}
        for sequence, row in enumerate(csv_rows(details, DETAIL_COLUMNS), 2):
            day = integer(int(row["day"]), meta["start"] + 1)
            require(day <= meta["end"] and row["product"] in meta["products"] and (row["src"], row["dst"]) in directions
                    and row["region"] + "/" + row["comparison"] in BANDS
                    and row["arrival_status"] in ("market", "unregistered", "unobserved"), f"商機CSV参照範囲不正: {sequence}")
            if row["region"] == "Pilton":
                require(all(meta["cities"][row[k]]["province"] == "Pilton" for k in ("src", "dst")), "Pilton圏外の明細")
            for key in ("day", "arrival_day", "qty", "sold", "unsold"):
                row[key] = integer(int(row[key])) if row[key] else None
            for key in ("ask", "departure_bid", "cost", "expected_G", "expected_G_per_day", "unsold_cost_G", "cash_G", "complete_G"):
                row[key] = float(row[key]) if row[key] else None
            require(row["arrival_day"] > day and row["qty"] > 0, "商機CSVの数量または到着日が不正")
            if row["arrival_status"] == "unobserved":
                require(row["arrival_day"] > meta["end"] and row["cash_G"] is None, "範囲外の商機に到着実測あり")
            else:
                require(row["arrival_day"] <= meta["end"] and row["sold"] + row["unsold"] == row["qty"], "商機CSVの到着数量が不整合")
            db.execute("INSERT INTO land_opportunity VALUES(?,?,?,?)", (day, row["product"], sequence, dump(row)))
        require(digest(details) == report["details_sha256"], "読み取り中に商機CSVが変更されました")
    meta["opportunity"] = dict(summary=summary, source_sha256=report["source_sha256"], checker=CHECKER.name,
                               checker_sha256=report["checker_sha256"], start=report["start"], end=report["end"],
                               evidence=dict(file=evidence.name, sha256=hashlib.sha256(raw).hexdigest()),
                               details=dict(file=details.name, sha256=report["details_sha256"]) if details else None)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--details", type=Path)
    args = parser.parse_args()
    package(args.source, args.output, args.details)
