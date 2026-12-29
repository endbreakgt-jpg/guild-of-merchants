"""Check two-run alignment, opportunity evidence and read-only HTTP behavior."""
import argparse
import json
from contextlib import closing
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import urlopen
import threading

from contract import digest
from importer import read_db
from run_compare import compatibility
from viewer import Server, metadata


def check(a_path, b_path):
    fingerprints = [digest(p) for p in (a_path, b_path)]
    with closing(read_db(a_path)) as a_conn, closing(read_db(b_path)) as b_conn:
        a, b = metadata(a_conn), metadata(b_conn)
    assert compatibility(a, b)[0] == []
    assert "fingerprint" in compatibility(a, dict(b, fingerprint="different"))[0]
    assert "map.positions" in compatibility(a, dict(b, map={**b["map"], "positions": {}}))[0]
    assert "units" in compatibility(a, dict(b, units={}))[0]
    try:
        Server(a_path, 0, a_path)
        raise AssertionError("duplicate run accepted")
    except ValueError:
        pass
    with Server(a_path, 0, b_path) as server:
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        url = f"http://127.0.0.1:{server.server_port}"

        def send(path, **params):
            with urlopen(url + path + ("?" + urlencode(params) if params else ""), timeout=10) as stream:
                return json.load(stream)

        try:
            assert [r["run_id"] for r in send("/api/runs")] == [a["run_id"], b["run_id"]]
            params = dict(run=a["run_id"], other=b["run_id"], elapsed=120, group="DG01", tier="low")
            result = send("/api/compare", **params)
            assert result["compatible"] and result["in_range"] and result["differences"]
            assert result["left_day"] == a["start"] + 120 and result["right_day"] == b["start"] + 120
            assert result["left"]["job_deliver"] == 325 and result["right"]["job_deliver"] == 538
            assert abs(result["delta"]["total_G"]) < 1e-6
            assert not send("/api/compare", **dict(params, elapsed=999))["in_range"]
            selected = dict(run=b["run_id"], day=b["start"] + 10, city="RE0001", product="PR001", group="DG01")
            assert send("/api/day", **selected)["day"] == selected["day"]
            assert not send("/api/opportunities", run=b["run_id"], day=b["start"] + 10, product="PR001",
                            src="", dst="", after=0)["available"]
            assert a["opportunity"]["summary"]["national/current_500"]["positive_cash"] == 3934
            assert a["opportunity"]["summary"]["Pilton/current_500"]["positive_cash"] == 742
            with closing(read_db(a_path)) as cached:
                sample = json.loads(cached.execute("SELECT body FROM land_opportunity LIMIT 1").fetchone()[0])
            actual = send("/api/opportunities", run=a["run_id"], day=sample["day"], product=sample["product"],
                          src=sample["src"], dst=sample["dst"], after=0)
            assert actual["available"] and sample in [{k: v for k, v in row.items() if k != "csv_line"} for row in actual["rows"]]
            try:
                send("/api/compare", **dict(params, other=a["run_id"]))
            except HTTPError as error:
                assert error.code == 400
            else:
                raise AssertionError("same run comparison accepted")
        finally:
            server.shutdown()
            thread.join()
    assert fingerprints == [digest(p) for p in (a_path, b_path)]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("primary", type=Path)
    parser.add_argument("secondary", type=Path)
    opts = parser.parse_args()
    check(opts.primary, opts.secondary)
    print("120-day alignment, duplicate/missing/incompatible runs and opportunity evidence OK")
