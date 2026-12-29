"""Check land market and daily provenance with unmodified JSONL and a footer-less copy."""
import argparse
from contextlib import closing
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace

from importer import build, read_db
from viewer import metadata, series, snapshot

CITY, PRODUCT, GROUP = "RE0001", "PR001", "DG01"


def check(source, db, *, partial=False):
    with source.open(encoding="utf-8") as f:
        header = json.loads(next(f))
        selected_days = {}
        footer = None
        last_line = 1
        for line, raw in enumerate(f, 2):
            if line in (2, header["days"] + 1, header["days"] + 2):
                row = json.loads(raw)
                if "final" in row:
                    footer = row["final"]["core"]
                else:
                    selected_days[row["day"]] = line, row
            last_line = line

    base = "53895c518a3e2ca36bb3495a0d97a593fc5a02c7"
    build(SimpleNamespace(command="import", source=source, db=db, run_id="fixture", base_sha=base,
                          implementation_sha=base, replace=False, allow_partial=partial, audit_report=None))
    with closing(read_db(db)) as db_conn:
        meta = metadata(db_conn)
        assert meta["complete"] is not partial
        plot = {row["day"]: row for row in series(db_conn, meta, CITY, PRODUCT, GROUP, "")}
        for day in (meta["start"], *selected_days):
            doc = snapshot(db_conn, meta, day, CITY, PRODUCT, GROUP)
            market = next(r for r in doc["markets"] if (r["city"], r["product"]) == (CITY, PRODUCT))
            line, raw_day = selected_days.get(day, (1, None))
            assert doc["source"]["line"] == plot[day]["line"] == line
            if raw_day is not None:
                assert doc["source"]["accounts"] == raw_day["funds"]
                assert doc["source"]["digest"] == raw_day["digest"]
                assert doc["source"]["core_digest"] == raw_day["core_digest"]

            if day == meta["start"]:
                checkpoint, market_line, phase = header["initial"]["core"], 1, "initial_checkpoint"
            elif header["level"] == "off":
                checkpoint = footer if day == meta["end"] else None
                market_line = last_line if checkpoint is not None else None
                phase = "final_checkpoint" if checkpoint is not None else None
            else:
                checkpoint, market_line, phase = None, line, "after_land_commit"
            if checkpoint is not None:
                expected_qty = checkpoint["stock"][CITY][PRODUCT]["qty"]
                expected_price = checkpoint["price"][CITY][PRODUCT]
                assert doc["checkpoint"]["line"] == market_line
            elif market_line is not None:
                expected = raw_day["market_final"][CITY][PRODUCT]
                expected_qty, expected_price = expected["qty"], expected["mid"]
                if "core" in raw_day:
                    phase = "after_core_commit"
            else:
                expected_qty = expected_price = None
                assert "checkpoint" not in doc
            assert market["market_line"] == plot[day]["market_line"] == market_line
            assert market["price_info"].get("line") == plot[day]["price_line"] == market_line
            assert market["price_info"].get("phase") == plot[day]["price_phase"] == phase
            assert market["qty"] == plot[day]["qty"] == expected_qty
            assert market["price_info"].get("mid") == plot[day]["mid"] == expected_price
        if partial:
            assert all(row["qty"] is None and row["mid"] is None and row["market_line"] is None
                       for day, row in plot.items() if day > meta["start"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("off", "summary", "core"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temporary:
        root = Path(temporary)
        for mode in ("off", "summary", "core"):
            check(getattr(args, mode), root / f"{mode}.sqlite")

        with args.off.open("rb") as source, (root / "partial.jsonl").open("wb") as destination:
            header = source.readline()
            destination.write(header)
            # Include every daily row, so the last daily row cannot be mistaken for a closing checkpoint.
            for _ in range(json.loads(header)["days"]):
                destination.write(source.readline())
        check(root / "partial.jsonl", root / "partial.sqlite", partial=True)
    print("Land origin checks passed: initial, daily and final, footer-less off, summary and core/detail")


if __name__ == "__main__":
    main()
