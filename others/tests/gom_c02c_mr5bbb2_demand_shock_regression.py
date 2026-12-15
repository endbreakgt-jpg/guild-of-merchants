"""Run after the full carrier and demand checks. Never mutate the originals."""
import sys
from copy import deepcopy
from pathlib import Path
from gom_c02c_mr5ap_performance_check import check as performance
from gom_c02c_mr5bbb1_road_shock_check import check as roads, read
from gom_c02c_mr5bbb2_demand_shock_check import CITY,verify_header,verify_day

raw,old = map(Path,sys.argv[1:])
performance(old/'off.jsonl',raw/'off.jsonl')
roads(old)
for name,reference,n in [('fast',raw/'S2.jsonl',26),('DL',old/'DL.jsonl',8),('DLB',old/'DLB.jsonl',8)]:
    h,rows = read(raw/(name+'.jsonl'))
    other,control = read(reference)
    assert len(rows)==n and h['digest']==other['digest']
    for a,b in zip(rows,control):
        assert a['day']==b['day'] and a['digest']==b['digest']
        if name=='fast':
            assert a['demand_state']==b['demand_state']
    print(name,'OK',n)

header,rows = read(raw/'S2.jsonl')
for key,value in [('start',133),('pid','PR015'),('factor',2)]:
    changed = dict(header['demand_shock'],**{key:value})
    try:
        verify_header(dict(header,demand_shock=changed))
    except AssertionError:
        continue
    raise AssertionError(key)
for i,keys in [(14,['demand_state','factor']),(14,['ale','classes','low','price','quantities','PR007']),
               (0,['ale','substitutions',0,'quantity']),(14,['flows',CITY,'PR007','current_normal_used']),
               (14,['ale','forecast',0,'qty']),(14,['ale','classes','high','current','unmet'])]:
    altered = deepcopy(rows[i])
    target = altered
    for key in keys[:-1]:
        target = target[key]
    target[keys[-1]] += 1
    try:
        verify_day(altered,rows[i-1]['reference'][CITY] if i else header['opening_prices'])
    except AssertionError:
        continue
    raise AssertionError(keys)
print('negative controls OK')
