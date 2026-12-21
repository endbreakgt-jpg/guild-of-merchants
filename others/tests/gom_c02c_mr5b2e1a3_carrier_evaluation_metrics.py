"""MR-5b-2e-1a-3. Pure functions for daily and windowed observations."""
from collections import Counter
from math import isclose,isfinite


def close(x,y):
    assert abs(x-y)<1e-7,(x,y)


def fill(w,u):
    assert 0<=u<=w+1e-9 and isfinite(w)
    if w:
        return 100*(w-u)/w


def streak(flags):
    run=best=left=0
    for n,flag in enumerate(flags):
        run=run+1 if flag else 0
        best=max(best,run)
        if run==n+1:
            left=run
    return left,best,run


def grid(rows,days,cities):
    result={}
    for day,city,fixed,w,u,run in rows:
        assert (day,city) not in result
        fill(w,u)
        result[day,city]=(w,u)
    assert set(result)=={(d,c) for d in days for c in cities}
    return result


def compare(base,test,keys):
    x=Counter(dict(new=0,resolved=0,persistent=0,clear=0,new_qty=0,resolved_qty=0,persistent_gain=0))
    change=0
    for key in keys:
        a,b=base[key][1],test[key][1]
        change+=a-b
        if a>1e-9 and b>1e-9:
            x['persistent']+=1
            x['persistent_gain']+=a-b
        elif a>1e-9:
            x['resolved']+=1
            x['resolved_qty']+=a
        elif b>1e-9:
            x['new']+=1
            x['new_qty']+=b
        else:
            x['clear']+=1
    assert sum(x[k] for k in ('new','resolved','persistent','clear'))==len(keys)
    close(change,x['resolved_qty']-x['new_qty']+x['persistent_gain'])
    return dict(x,unmet_gain=change)


def motion(a,relay,reason,day):
    if not a['enroute']:
        if reason=='wait':
            return 'wait',0
        return 'other',0
    assert day<a['arrival_day']
    if 'carrier_job' in a:
        t=a['carrier_job']
        assert t['departure_day']<=day<t['eta']==a['arrival_day']
        if t['load_used']:
            return 'loaded',t['load_used']
        return 'empty',0
    p=relay[a['id']]
    if p['leg']==0 and p['jobs'][1]['actor']==a['id']:
        return 'pickup',0
    return 'loaded',p['load']


def sales(events):
    outcomes=Counter()
    for e in events:
        b=e['forecast']
        if b:
            outcomes['back' if b['z']==e['src'] else 'third']+=1
            t=e['outcome']
            if isinstance(t,int):
                outcomes['hit']+=1
                outcomes['same']+=int(e['first_same_ids'])
            else:
                assert t in ('moving','censored','miss')
                outcomes[t]+=1
    assert outcomes['back']+outcomes['third']==sum(outcomes[k] for k in ('hit','miss','moving','censored'))
    count=outcomes['hit']+outcomes['miss']
    return {k:outcomes[k] for k in ('back','third','hit','same','miss','moving','censored')} | {
        'hit_pct':100*outcomes['hit']/count if count else None}


def opportunities(series):
    current={}
    total=zero=best=long_enough=0
    for day in series:
        zero+=not day
        total+=len(day)
        current={key:current.get(key,0)+1 for key in day}
        best=max(best,max(current.values(),default=0))
        long_enough+=sum(n>=day[key] for key,n in current.items())
    return dict(positive=total,zero_days=zero,longest=best,span_proxy=long_enough)
