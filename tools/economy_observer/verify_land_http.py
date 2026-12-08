"""Check the local read-only observer boundary with a verified land cache."""
import argparse
import http.client
import json
import shutil
import tempfile
import threading
from pathlib import Path
from urllib.parse import urlencode

from contract import digest
from viewer import Server


def check(path):
    before = digest(path)
    with tempfile.TemporaryDirectory() as temporary:
        copy = Path(temporary, "日本語 observer.sqlite")
        shutil.copyfile(path, copy)
        with Server(copy, 0) as server:
            task = threading.Thread(target=server.serve_forever)
            task.start()
            try:
                def request(url, *, method="GET", headers=None):
                    with_client = http.client.HTTPConnection("127.0.0.1", server.server_port, timeout=8)
                    try:
                        with_client.request(method, url, headers=headers or {})
                        response = with_client.getresponse()
                        return response.status, response.read(), response.headers
                    finally:
                        with_client.close()

                status, body, headers = request("/api/meta")
                assert status == 200 and "connect-src 'self'" in headers["Content-Security-Policy"]
                meta = json.loads(body)
                assert (len(meta["cities"]), len(meta["routes"]), len(meta["ports"])) == (24, 30, 6)
                basics = dict(run=meta["run_id"], city="RE0001", product="PR001", group="DG01")
                timestamp = min(meta["start"] + 2, meta["end"])
                day = "/api/day?" + urlencode(dict(basics, day=timestamp))
                status, body, _ = request(day)
                assert status == 200
                data = json.loads(body)
                assert data["day"] == timestamp
                if meta["availability"]["all_actors"] and timestamp == 121:
                    npc = next(a for a in data["land"]["actors"] if a["id"] == "NPC01")
                    assert npc["leg"]["route"] == "RT01" and npc["leg"]["progress"] == .5
                    first = json.loads(request("/api/day?" + urlencode(dict(basics, day=120)))[1])
                    market = next(r for r in first["markets"] if (r["city"], r["product"]) == ("RE0001", "PR001"))
                    assert market["qty"] == 13.4632 and market["price_info"]["pricing_qty"] == 16.4632
                assert request(day + "&day=120")[0] == 400
                for field, val in dict(run="wrong", city="RE9999", product="PR999", day=999999).items():
                    params = dict(basics, day=timestamp)
                    params[field] = val
                    assert request("/api/day?" + urlencode(params))[0] == 400
                assert request(day, headers={"Host": "example.org"})[0] == 400
                assert request("/api/meta", method="POST")[0] == 405
                assert request("/../project.godot")[0] == 404
                assert request("/api/sql?query=select")[0] == 404
                assert request("/api/series?" + urlencode(dict(basics, placement="")))[0] == 200
                if meta["availability"]["events"]:
                    start = meta["start"] + 1
                    event_params = dict(run=meta["run_id"], start=start, end=start, kind="", id="", cursor="")
                    previous = 0
                    pages = 0
                    while True:
                        status, body, _ = request("/api/events?" + urlencode(event_params))
                        assert status == 200
                        record = json.loads(body)
                        assert record["rows"] and len(record["rows"]) <= 50
                        for row in record["rows"]:
                            assert row["sequence"] > previous and row["line"] == 2
                            previous = row["sequence"]
                        pages += 1
                        if not record["more"]:
                            break
                        event_params["cursor"] = record["more"]
                        assert pages < 40
                    job = json.loads(request("/api/events?" + urlencode(dict(event_params, kind="job", id="1", cursor="")))[1])
                    assert any(r["type"] == "order_allocate" for r in job["rows"])
                    route = dict(run=meta["run_id"], start=start, end=start, src="RE0001", dst="RE0002")
                    routes = json.loads(request("/api/routes?" + urlencode(route))[1])
                    leg = next(r for r in routes["rows"] if r["scope"] == "logistics")
                    assert (leg["cap"], leg["capacity_days"], leg["empty"], leg["paid_G"]) == (24, 48, 0, 4.94)
                    settlement = json.loads(request("/api/settlements?" + urlencode(dict(
                        run=meta["run_id"], day=start, city="RE0001", account="job:1")))[1])
                    assert any(r["relationship"] == "id" and r["reason"] == "commission_goods_reserve" for r in settlement["rows"])
                    assert request("/api/routes?" + urlencode(dict(route,dst="RE9999")))[0] == 400
                    assert request("/api/events?" + urlencode(dict(event_params,kind="job",id="1 OR 1=1")))[0] == 400

                alternate = copy.with_name("replacement.sqlite")
                shutil.copyfile(path, alternate)
                alternate.replace(copy)
                assert request(day)[0] == request("/api/meta")[0] == 500
            finally:
                server.shutdown()
                task.join()
    assert digest(path) == before


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("database", type=Path)
    args = parser.parse_args()
    check(args.database)
    print("HTTP boundary & day / series OK")
