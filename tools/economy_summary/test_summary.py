import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from summarize import compare, summarize


HERE = Path(__file__).resolve().parent
TESTS = HERE.parents[1] / "others/tests"
LEGS = ("mode,job,actor,leg,release,reward,spent,net\n"
        "B,1,U,1,120,1,3,-2\nB,1,V,2,179,3,1,2\n")
TABLE = "mode,lo,hi,relay_done,legs,parent_net\nB,120,139,0,1,0\nB,120,179,1,2,0\n"


class SummaryTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "source.csv"

    def run_legs(self, data=LEGS, window=(120, 179)):
        self.path.write_text(data, encoding="utf-8-sig")
        return summarize(self.path, "mode", "net", 1, "legs", window)

    def test_historical_contracts(self):
        prefix = "gom_c02c_mr5b2c_relay_profit_"
        data = summarize(TESTS / (prefix + "contracts.csv"), "mode", "net", 1, "contracts")
        compare(data, TESTS / (prefix + "comparison.csv"), None)
        self.assertEqual(data["A"]["negatives"], 4)
        self.assertEqual(len(data["A"]["examples"]), 1)
        self.assertEqual(data["C"]["complete_pairs"], 3)

    def test_inclusive_and_overlapping(self):
        data = self.run_legs()
        self.path.write_text(TABLE, encoding="utf8")
        compare(data, self.path, (120, 179))
        self.assertEqual(data["B"]["total"], 0)

    def test_partial(self):
        data = self.run_legs(window=(120, 139))
        self.assertEqual(data["B"]["single_legs"], 1)
        self.path.write_text(TABLE, encoding="utf8")
        with self.assertRaises(ValueError):
            compare(data, self.path, (120, 139))

    def test_mismatch(self):
        data = self.run_legs()
        for table in [TABLE.replace("179,1,2,0", "179,1,2,3"), TABLE + TABLE.splitlines(True)[-1],
                      TABLE.replace("179", "178"), TABLE.replace("B,", "C,")]:
            with self.subTest(table=table), self.assertRaises(ValueError):
                self.path.write_text(table, encoding="utf8")
                compare(data, self.path, (120, 179))

    def test_bad_data(self):
        for data in ["", LEGS.splitlines(True)[0], LEGS.replace("net", "spent"),
                     LEGS.replace("net", "missing"), LEGS + "short\n",
                     LEGS.replace("V", "U"), LEGS.replace("V,2", "V,1"),
                     LEGS.replace("-2", "-3"), LEGS.replace("-2", "NaN"),
                     LEGS.replace("-2", "Inf"), LEGS.replace("-2", "")]:
            with self.subTest(data=data), self.assertRaises(ValueError):
                self.run_legs(data)

    def test_empty_period(self):
        with self.assertRaises(ValueError):
            self.run_legs(window=(140, 159))

    def test_generic(self):
        self.path.write_text('city,value\n"a,b",-0.1\n"a,b",0.1\n', encoding="utf8")
        item = summarize(self.path, "city", "value", 0)["a,b"]
        self.assertEqual((item["count"], item["total"], item["examples"]), (2, 0, []))

    def test_cli_failure(self):
        self.path.write_text(LEGS.replace("-2", "-3"), encoding="utf8")
        for args, code in [(["--relay", "legs"], 1), (["--metric", "net", "--limit", "-1"], 2)]:
            proc = subprocess.run([sys.executable, str(HERE / "summarize.py"), str(self.path), *args],
                                  capture_output=True)
            self.assertEqual((proc.returncode, proc.stdout), (code, b""))


if __name__ == "__main__":
    unittest.main()
