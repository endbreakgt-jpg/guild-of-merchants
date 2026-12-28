"""#104保存対の補助照合。ET-3bの正式な実行証跡認定は行わない。"""
from pathlib import Path
from tools.economy_test_lab.infra_audit.c01 import iter_jsonl_records, _strip_for_state, DEFAULT_OMIT_KEYS

def rows(name):
    return iter_jsonl_records(Path('/tmp/q5d', name), name)

for (n, a), (_, b) in zip(rows('old101.jsonl'), rows('new101.jsonl'), strict=True):
    if n == 1:
        assert a['seed'] == 40401
        assert _strip_for_state(a, omit_keys=DEFAULT_OMIT_KEYS) == _strip_for_state(b, omit_keys=DEFAULT_OMIT_KEYS)
        a, b = a['initial'], b['initial']
    assert a['day'] == min(118+n,239), n
    if n <= 121:
        assert 'digest' in a and 'funds' in a and 'stock' in a
    assert _strip_for_state(a, omit_keys=DEFAULT_OMIT_KEYS) == _strip_for_state(b, omit_keys=DEFAULT_OMIT_KEYS), n
assert n == 122 and a == dict(complete=True, day=239, rng=197902706)
print(n, a)
