"""Regenerate #91 tables from the extended B run without a second simulation."""
import sys, csv, hashlib, json
from pathlib import Path

assert __debug__
here=Path(__file__).parent
q=here/'gom_c02c_mr5b2d_logistics_evaluation'
root=Path(sys.argv[1])
src=root/'B91.jsonl'
old=Path(str(q)+'_report.py')
code=old.read_text()
# The old 21-day PR89 cross-version comparison is already recorded in PR91.
# Replace that one call with direct comparison to the registered PR91 tables.
assert code.count('\ncheck_ref()\n')==1
sys.argv=[str(old),str(root),'B',str(root/'repeat')]
env={'__name__':'__main__'}
exec(compile(code.replace('\ncheck_ref()\n','\n'),str(old),'exec'),env)
assert len(env["tables"])==17
for name in sorted(env['tables']):
    ref=Path(str(q)+'_B_'+name+'.csv')
    actual=root/('repeat_'+name+'.csv')
    skip=set("advance_ms observed_ms p50 p95 max_ms observed_p50 search_ms quote_ms".split())
    def stable(path):
        with path.open() as f:
            return [{k:v for k,v in r.items() if k not in skip} for r in csv.DictReader(f)]
    assert stable(ref)==stable(actual),name
    print(name,hashlib.sha256(ref.read_bytes()).hexdigest())
print('A03 OK')
