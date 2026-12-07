"""Compare all 121 checkpoints and audit traced runs from raw economic ledgers."""
import argparse
import json
from decimal import Decimal
from pathlib import Path

from gom_c01b3ar2_purchase_check import read_run, rows
from gom_c01b3c2r_recovery_check import recovery_audit

BASE = "1ea58aa48b4f71c560cd3e943042d2513a3fb059"
RUNS = (
    "base-default", "new-default", "base-finite", "new-finite", "observe-full",
    "observe-reduced", "observe-off", "resume-off", "resume-observe",
)


def verify(directory):
    runs = {name: read_run(directory / (name + ".json"), 120) for name in RUNS}
    for name, run in runs.items():
        base = runs["base-default" if name.endswith("-default") else "base-finite"]
        assert (run["rows"], run["rng"]) == (base["rows"], base["rng"]), name
        assert run["opening"] == base["opening"] and run["ending"] == base["ending"], name
        assert run["warehouse"] == base["warehouse"], name
        settings = run["settings"].copy()
        settings.pop("game_version")
        assert settings == {key: value for key, value in base["settings"].items() if key != "game_version"}, name
        assert settings["ver"] == 3 and settings["master_revision"] == 5
        assert bool(run["catalog_hash"]) == (run["observation"] == "observe")
        record = dict(run=name, checkpoints=len(run["rows"]), rng=run["rng"], final_state=run["rows"][-1]["state"],
                      elapsed_s=run["elapsed_usec"] / 1e6, step_s=run["step_usec"] / 1e6)
        if run["trace"]:
            folder = Path(run["trace"])
            meta = json.loads((folder / "session.txt").read_text())
            assert meta["schema_version"] == 21 and meta["sha"] == BASE, name
            audit = recovery_audit(run)
            record.update({key: value for key, value in audit.items() if key.endswith("_error") and isinstance(value, str)})
            for key in ("world_error", "account_error", "product_error"):
                assert abs(Decimal(record[key])) <= Decimal("0.000001"), (name, key)
            if run["finance_mode"] == "finite":
                record["min_managed"] = str(min(
                    Decimal(row[key]) for row in rows(folder, "finance_accounts_daily")
                    for key in ("opening", "closing", "min_intraday")
                ))
                assert Decimal(record["min_managed"]) >= 0, name
            record["trace_bytes"] = sum(file.stat().st_size for file in folder.iterdir() if file.is_file())
            record["audit_s"] = audit["analysis_s"]
        else:
            record["audit"] = "identical daily state, next RNG and endpoints to audited base-finite; no raw trace"
        print(json.dumps(record), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("results", type=Path)
    verify(parser.parse_args().results)
