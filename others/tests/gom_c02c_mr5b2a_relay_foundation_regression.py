"""Compare completed off/empty cases against previously verified raw traces."""
import sys
from pathlib import Path
from gom_c02c_mr5ap_performance_check import check
from gom_c02c_mr5bbb1_road_shock_check import read

root,perf,ale = map(Path,sys.argv[1:])
for name in ['A','D']:
    check(perf/('new-'+name+'.jsonl'),root/(name+'.jsonl'))
for name in ['DL','DLB','base','empty']:
    h,rows = read(root/(name+'.jsonl'))
    ref,old = read(ale/((name if name.startswith('DL') else 'S0')+'.jsonl'))
    assert len(rows)==8 and len(old)>=8
    for k in ['digest','geo','settings','scale','meta']:
        assert h[k]==ref[k]
    for a,b in zip(rows,old):
        assert (a['day'],a['digest'])==(b['day'],b['digest'])
    print(name,'OK')
