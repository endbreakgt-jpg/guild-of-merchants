"""Build the ET-3b real C01 plan for the authorized #104 substitute."""
import hashlib
import json
import sys
from pathlib import Path

if not __debug__:
    raise SystemExit("assertions required")
folder = Path(sys.argv[1]).resolve()
old = "933ebae0baa9bb1ffbdd8de5d181534dd1af81a8"
new = "5444879978d51fd6e7b767edb039e121b2e30007"


def artifact(f):
    with f.open("rb") as stream:
        return dict(path=f.name, size_bytes=f.stat().st_size,
                    sha256=hashlib.file_digest(stream, "sha256").hexdigest())


def role(name, sha, mode):
    f = folder / (name+".jsonl")
    log = folder / (name+".log")
    assert "autonomy PASS 239" in log.read_text() and "ERROR" not in log.read_text()
    with f.open("rb") as stream:
        h = json.loads(next(stream))
        for i in range(120):
            line = next(stream)
        end = json.loads(line)
        footer = json.loads(next(stream))
        assert not stream.read()
    assert footer == {"complete":True, "day":239, "rng":197902706}
    assert h["scale"] == "0.025" and h["seed"] == 40401
    assert end["digest"] == "58beef3c561a8079b2dc3901f9aa7bed466cfb9a3229ec8b936f9a5350d029de"
    return dict(run_id=name, baseline_code_sha=old, target_code_sha=sha, observer_code_sha=sha,
                godot_version="4.3.stable.official.77dcf97d8",
                godot_binary_sha256="6e100966e49c69a2d4c163673f606eec1bafe54b4c6170eec5a6a2ee50756ddd",
                seed=40401, initial_day=119, updates=120, exit_code=0, pass_day=239, error_count=0,
                master_fingerprint=h["master"]["fingerprint"], geo_fingerprint=h["geo"],
                final_digest=end["digest"], final_rng=footer["rng"],
                settings=dict(mode=mode, factor=0.025, preserve=False, threshold=0, capacity_unit="none",
                              instrumentation=dict(enabled=True, detail=True)),
                artifacts=dict(raw_jsonl=artifact(f), run_log=artifact(log)))


plan = dict(schema="et3b-infra-v1", data_class="real", case_id="product_t2", raw_format="5d-jsonl-v1",
            comparison_kind="legacy_vs_disabled_120d", input_dir=str(folder), check_scopes=["c01"],
            roles=dict(baseline=role("new101", old, "legacy"), candidate=role("new_omitted", new, "disabled")))
print(json.dumps(plan, indent=2))
