"""MR-5b-B. Compare serial 35-day runs with identical player policy."""
import csv
import json
import math
import statistics as st
import sys
from pathlib import Path

raw, out = map(Path,sys.argv[1:3])
out.mkdir(exist_ok=True)
rows = []
for name in ('old35','new35'):
    header,*days,end = map(json.loads,(raw/(name+'.jsonl')).open())
    assert len(days)==35 and end['complete'] and end['day']==154
    assert header['kind']=='D' and end['rng']==197902706
    values = [d['us'] for d in days]
    metrics = dict(day=values,digest=[d['audit_us'] for d in days],
                   morning=[sum(a['usec'] for a in d['decisions']) for d in days])
    metrics['trade'] = [e['usec'] for d in days for e in d['events']+d['npc'] if 'side' in e and 'usec' in e]
    metrics['carrier_load'] = [e['usec'] for d in days for e in d['npc'] if e.get('trip',{}).get('jobs')]
    metrics['carrier_delivery'] = [e['usec'] for d in days for e in d['deliveries'] if e['trip']['jobs']]
    for n in (5,7):
        metrics['window'+str(n)] = [sum(values[i:i+n]) for i in range(36-n)]
    for i,label in enumerate(('ship','arrive')):
        events = [d['background'][i] for d in days if 'background' in d]
        for field in ('usec','match_usec','scans','days'):
            metrics[label+'_'+field] = [e[field] for e in events]
        metrics[label+'_searches'] = [int(bool(e['scans'])) for e in events]
        if not i:
            metrics['zero_slot_roads'] = [30-len(e['slots']) for e in events]
    for k,x in metrics.items():
        if x:
            rows.append([name,k,len(x),sum(x),round(st.mean(x),2),st.median(x),sorted(x)[math.ceil(.95*len(x))-1],max(x)])
with (out/'performance.csv').open('w') as f:
    w = csv.writer(f,lineterminator='\n')
    w.writerow(['run','metric','n','sum','mean','median','p95','max'])
    w.writerows(rows)
