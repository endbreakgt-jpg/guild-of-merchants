"""Summarize already audited run files. All times are microseconds."""
import csv
import hashlib
import json
import math
import sys
from pathlib import Path
from statistics import median


def daily(mode,r):
    s,t = r['shipment'],r['received']
    bg = list(r['bg'].values())
    wait = [j for j in bg if j['state']=='waiting']
    day = r['day']
    edges = t.get('edges',[])
    return dict(mode=mode,day=day,us=r['us'],logistics_us=s['usec']+t['usec'],
                candidates=s.get('candidates'),rebuilds=s.get('rebuilds'),
                replan_days=s['days']+t['days'],scans=s['scans']+t['scans'],
                sent=sum(j['quantity'] for j in s['jobs']),
                arrived=sum(j['quantity'] for j in t['jobs']),
                open_contracts=len({j.get('contract',j['job_id']) for j in bg}),
                pending=sum(j['quantity'] for j in bg),waiting=len(wait),
                max_wait=max((day-j['wait_since'] for j in wait),default=0),
                max_age=max((day-j['departure_day'] for j in bg),default=0),
                delayed=len(s.get('delayed',{})),resumed=len(s.get('resumed',[])),
                held_goods=sum(j['reserved_goods'] for j in bg),
                held_fee=sum(j.get('freight',0) for j in bg),
                seller=sum(j['goods'] for j in t['jobs']),
                fare=sum(x+y for _,_,_,_,x,y in edges),
                **s.get('skipped',{k:None for k in ('capacity','funds','price','protection','route','supply')}))


def records(path,mode,n):
    with path.open() as stream:
        next(stream)
        for day in range(120,120+n):
            row = daily(mode,json.loads(next(stream)))
            assert row['day']==day
            yield row
        assert json.loads(next(stream))==dict(complete=True,day=119+n,rng=197902706)
        assert not stream.readline()


def summary(rows):
    out = dict(mode=rows[0]['mode'],updates=len(rows))
    for key in ('us','logistics_us'):
        values = sorted(r[key] for r in rows)
        out[key+'_p50'] = median(values)
        out[key+'_p95'] = values[math.ceil(.95*len(values))-1]
        out[key+'_max'] = values[-1]
    for key in ('sent','arrived','seller','fare','delayed','resumed'):
        out[key] = sum(r[key] for r in rows)
    for key in ('pending','open_contracts','waiting','max_wait','max_age','candidates','rebuilds'):
        out['peak_'+key] = max((r[key] for r in rows if r[key] is not None),default=None)
    assert out['sent']-out['arrived']==rows[-1]['pending']
    return out


def save(prefix,kind,rows):
    with open(str(prefix)+'_'+kind+'.csv','w',newline='') as stream:
        w = csv.DictWriter(stream,fieldnames=list(rows[0]),lineterminator='\n')
        w.writeheader()
        w.writerows(rows)


if __name__=='__main__':
    d,prefix = map(Path,sys.argv[1:3])
    days,perf = [],[]
    for mode,label in [('legacy','leg101'),('adjacent8','adj101'),('infra8','infra102')]:
        rows = list(records(d/(label+'.jsonl'),mode,8))
        days.extend(rows)
        perf.append(summary(rows))
    save(prefix,'daily',days)
    save(prefix,'perf',perf)
    info = []
    for label in ('omit101','leg101','adj101','infra102','quiet102','light102','old101','new101'):
        path = d/(label+'.jsonl')
        with path.open('rb') as f:
            digest = hashlib.file_digest(f,'sha256').hexdigest()
        info.append(dict(run=label,bytes=path.stat().st_size,sha256=digest))
    save(prefix,'hash',info)
