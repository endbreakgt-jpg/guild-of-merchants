"""Exercise the launcher target from another directory without an external browser."""
import argparse
import json
import os
import signal
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.request import urlopen

from contract import digest

CLI = Path(__file__).with_name("observer.py")


def check(database):
    database = database.resolve()
    original = digest(database)
    if os.name != "nt":
        signal.signal(signal.SIGINT, signal.default_int_handler)
    with tempfile.TemporaryDirectory() as work:
        filename = Path(work, "起動 検証.sqlite")
        # DB path is supplied by the caller and remains read-only throughout the test.
        filename.symlink_to(database)
        command = [sys.executable, str(CLI), "serve", str(filename)]
        if os.name == "nt":
            raise ValueError("自動起動の試験はPOSIX用。WindowsのbatはREADMEから実機で確認")
        env = dict(os.environ, BROWSER="/bin/true")
        for _ in range(3):
            with subprocess.Popen([*command, "--port", "0", "--open-browser"], cwd=work, env=env, text=True,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE) as child:
                try:
                    url = child.stdout.readline().split()[0]
                    assert url.startswith("http://127.0.0.1:") and not url.endswith(":0/")
                    with urlopen(url + "api/meta", timeout=5) as response:
                        assert json.load(response)["run_id"]
                    conflict = subprocess.run([*command, "--port", url.rsplit(":", 1)[1].rstrip("/")],
                                              cwd=work, capture_output=True, text=True, timeout=5)
                    assert conflict.returncode and "エラー:" in conflict.stderr
                finally:
                    child.send_signal(signal.SIGINT)
                    try:
                        child.communicate(timeout=5)
                    except subprocess.TimeoutExpired:
                        child.kill()
                        child.communicate()
                        raise
                assert child.returncode == 0
        absent = subprocess.run([sys.executable, str(CLI), "serve", str(Path(work, "missing.sqlite"))],
                                cwd=work, capture_output=True, text=True, timeout=5)
        assert absent.returncode and "エラー:" in absent.stderr
    assert digest(database) == original


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("database", type=Path)
    args = parser.parse_args()
    check(args.database)
    print("3 restarts, actual URL, other cwd, unicode path, port collision, missing DB and source SHA OK")
