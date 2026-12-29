"""Run PR33's seed/trace harness with optional observation in a disposable project."""
import argparse
import os
from pathlib import Path
import resource
import shutil
import subprocess
import tempfile
from time import perf_counter

BASE = "ad34528e93741ee0765fad1a402107837ffd3c37"
OBSERVER = "res://others/tests/gom_c02b2a_carrier_diagnosis_observe.gd"
SOURCE = Path("scripts/world.gd")


def instrument(project):
    script = project / SOURCE
    source = script.read_text()
    patches = [
        ("func finalize_day() -> void:",
         f'var _carrier_diagnosis = preload("{OBSERVER}").new()\n\nfunc finalize_day() -> void:'),
        ('        if just_arrived:\n            if _trace.active:',
         '        if carrier:\n            _carrier_diagnosis.turn(self,t,just_arrived,can_redepart,previous_kind)\n'
         '        if just_arrived:\n            if _trace.active:'),
        ('    _day_in_progress = false\n    day_advanced.emit(day)',
         '    _day_in_progress = false\n    _carrier_diagnosis.close_day(self)\n    day_advanced.emit(day)'),
    ]
    tail = source.index("func _plan_recovering_carrier(")
    end = source.index("func _finish_carrier_leg(", tail)
    planner = source[tail:end]
    planner = planner.replace(
        '    if not direct.is_empty() and _dispatch_commission(t,direct):',
        '    var before: Dictionary = _carrier_diagnosis.direct(self,t,direct,incoming)\n'
        '    if not direct.is_empty() and _dispatch_commission(t,direct):\n'
        '        _carrier_diagnosis.accepted(self,t,before)')
    planner = planner.replace('    if not best.is_empty():',
                               '    _carrier_diagnosis.empty_search(self,t,occupied,incoming,best)\n'
                               '    if not best.is_empty():')
    assert planner.count('_carrier_diagnosis.') == 3
    source = source[:tail] + planner + source[end:]
    for old, new in patches:
        assert source.count(old) == 1, old
        source = source.replace(old, new)
    script.write_text(source)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("godot", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("trial", choices=["S0", "B"])
    parser.add_argument("days", type=int)
    parser.add_argument("trace", choices=["off", "full", "reduced"])
    parser.add_argument("--plain", action="store_true")
    args = parser.parse_args()
    root = Path.cwd()
    output = args.output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    assert not output.exists(), output
    assert (root / ".godot/imported").is_dir(), "Use the project's existing Godot 4.3 cache."
    with tempfile.TemporaryDirectory(prefix="carrier-project-") as scratch:
        project = root
        if not args.plain:
            project = Path(scratch) / "project"
            shutil.copytree(root, project, ignore=shutil.ignore_patterns(".git", "__pycache__"))
            instrument(project)
        data = tempfile.mkdtemp(prefix="carrier-xdg-", dir=output.parent)
        env = dict(os.environ, XDG_DATA_HOME=data, GOM_CARRIER_OBSERVATIONS=str(output)+".jsonl")
        cmd = [str(args.godot.resolve()), "--headless", "--path", str(project), "--script",
               "res://others/tests/gom_c02b1_logistics_sensitivity_run.gd", "--",
               "mixed_v1", str(args.days), args.trace, str(output), "finite", "demand_v1",
               BASE, "plain", "40401", "1000", args.trial]
        started = perf_counter()
        with output.with_suffix(".log").open("w") as log:
            subprocess.run(cmd, env=env, stdout=log, stderr=subprocess.STDOUT,
                           check=True, timeout=1800)
            usage = resource.getrusage(resource.RUSAGE_CHILDREN)
            print(f"wall={perf_counter()-started:.3f} cpu_user={usage.ru_utime:.3f} "
                  f"cpu_sys={usage.ru_stime:.3f} rss_kib={usage.ru_maxrss}", file=log)
        assert output.is_file(), "Godot exited without a complete run"


if __name__ == "__main__":
    main()
