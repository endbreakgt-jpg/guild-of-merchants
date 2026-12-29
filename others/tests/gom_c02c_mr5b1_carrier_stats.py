"""Timing boundaries mirror MR5a-P. Only simulation microseconds enter distributions."""
import csv
import json
import math
import statistics
import sys
from collections import defaultdict
from pathlib import Path

raw,out=map(Path,sys.argv[1:])
out.mkdir(exist_ok=True)
stats=[]
cases=[]
for name in ['ref-A','post-A','post-B','post-C','post-D','ref-long','post-long','load35',
             'ref-off','post-off','ref-profit_v1','post-profit_v1','pure','ui','audit-off','audit-full','CL','DL']:
    rows=list(map(json.loads,(raw/(name+'.jsonl')).open()))
    assert rows[-1]['complete'] and rows[-1]['rng']==197902706
    exit_code,wall,rss=(raw/(name+'.time')).read_text().split()
    assert int(exit_code)==0
    def emit(metric,values):
        a=sorted(values)
        if a:
            stats.append([name,metric,len(a),*(round(v/1000,3) for v in
                (statistics.mean(a),statistics.median(a),a[math.ceil(.95*len(a))-1],a[-1])),wall,rss])
    if len(rows)==1:
        for n in (1,3,5,7):
            emit('prefix_'+str(n),[rows[0]['prefix_us'][n-1]])
        continue
    days=rows[1:-1]
    duration=[d.get('us',d.get('usec')) for d in days]
    emit('day',duration)
    emit('digest',[d['audit_us'] for d in days if 'audit_us' in d])
    emit('morning_actions',[sum(e['usec'] for e in d['decisions']) for d in days if d['decisions']])
    emit('trade',[e['usec'] for d in days for e in d['npc']+d['events'] if 'key' in e])
    if len(days)>=35:
        for n in (5,7):
            emit('window_'+str(n),[sum(duration[i:i+n]) for i in range(len(days)-n+1)])
    groups=defaultdict(list)
    for d,us in zip(days,duration):
        starts=[e for e in d['npc'] if 'trip' in e]
        ends=d.get('deliveries',d.get('arrivals',[]))
        if not isinstance(ends,list):
            ends=[]
        for e in starts+ends:
            n=len(e['trip']['jobs'])
            assert e['scans']==(int(n>0) if e['delivery'] else 2*int(n>0))
            groups[('delivery' if e['delivery'] else 'booking')+('_mixed' if n>1 else '_'+str(n))].append(e['usec'])
        tasks=sum(len(e['trip']['jobs']) for e in starts)
        trades=sum('key' in e for e in d['npc'])
        scans=sum(e.get('scans',0) for e in d['npc']+ends)
        virtual=sum(e['days'] for e in d['npc']+ends if e.get('scans'))
        queries=sum(bool(e.get('plan',{}).get('cart')) for e in d['decisions'] if e.get('plan',{}).get('reason')=='loaded')
        cases.append([name,d['day'],us,trades,len(starts),tasks,len(ends),queries,scans,virtual])
        if len(days)==35:
            groups["virtual_days_"+str(virtual)].append(us)
            for label,v in [('npc_trade',trades),('jobs',tasks),('movement',len(starts)),('query',queries),('projection',scans)]:
                groups[label+('_0' if v==0 else '_1-3' if v<=3 else '_4+')].append(us)
    for k,v in sorted(groups.items()):
        emit(k,v)
for label,keys,values in [
    ('performance','run metric n mean_ms p50_ms p95_ms max_ms process_s peak_KiB',stats),
    ('daily','run day us npc_trades starts jobs arrivals queries local_cities local_virtual_days',cases)]:
    with (out/(label+'.csv')).open('w') as f:
        writer=csv.writer(f,lineterminator='\n')
        writer.writerow(keys.split())
        writer.writerows(values)
