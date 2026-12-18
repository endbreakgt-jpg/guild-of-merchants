"""MR5b2d read-only metrics. Run without -O."""
import sys,json,itertools
from pathlib import Path
from statistics import median
from gom_c02c_mr5b2c_relay_profit_check import audit,audit_records,accounts,eq

windows=[(120,139),(140,159),(160,179),(120,179),(120,140)]
def days(rows,n):
    assert [r['day'] for r in rows]==list(range(120,120+n))

def clean(d):
    if isinstance(d,dict):
        return {k:clean(v) for k,v in d.items() if k not in ('session','us','usec','usec_search','usec_quote','match_usec','homes','schema','detail')}
    if isinstance(d,list):return list(map(clean,d))
    return d

def ratio(a,b):
    return a/b if b else None

def household(y):
    c,z=y['current'],y['deferred']
    met=c['normal']+c['substituted']
    eq(c['wanted'],met+c['unmet'])
    lost=z['decay']+z['discard_open']+z['discard_close']
    eq(z['old']+z['accrued'],z['closing']+lost+z['repaid'])
    return ratio(met,c['wanted']),lost

def inputs(r):
    eq(r['desired'],r['used']+r['unmet'])
    return ratio(r['used'],r['desired'])

def opportunity(day,cash,local,note,tax,fares):
    if note['status']!='known' or not 0<=day-note['observed_day']<14 or not note['observed_day']<=note['received_day']<=day:
        return None
    found={}
    for key,b in note['rows'].items():
        pid=b['pid']
        if b['side']!='buy' or pid not in local or not b['registered']:continue
        ask,limit,size=local[pid]
        best=None
        for q in range(1,min(limit,b['qty'],(len(fares)-1)//size)+1):
            fare,t=fares[q*size]
            if q*ask+fare>cash:continue
            net=q*(b['price']*(1-tax)-ask)-fare
            if best is None or net>best[0]:best=(net,q,t,fare,ask,b['price'],key)
        if pid not in found or best and (not found[pid] or best>found[pid]):found[pid]=best
    return found

def overlap(a,b):
    return a['dest']==b['dest'] and max(a['departure_day'],b['departure_day'])<min(a['eta'],b['eta'])

def waiting(reason,idle):
    return idle and reason in ('wait','declined')

def convert(eta,bookings,next_empty,end):
    for d in sorted(bookings):
        if eta<=d<=end and d<next_empty:return d-eta
    if eta>end:return 'moving'
    return 'miss' if next_empty<=end else 'censored'

def combined(series):
    return [sum(day) for day in zip(*series,strict=True)]

def settled(t,end):
    if t['eta']<=end:return sum(j['reward'] for j in t['jobs'])-t['fare']['total']

def cases(root):
    h,r,f=audit(root/'short91.jsonl')
    days(r,8)
    for a,b in zip((root/'old91.jsonl').open(),(root/'short91.jsonl').open(),strict=True):
        assert clean(json.loads(a))==clean(json.loads(b))
    assert f['complete'] and f['rng']==197902706
    for obj,k in [(r[-1]['contracts']['21']['price'],'first'),(r[-1]['receipts']['21'],'remaining')]:
        obj[k]+=1
        try:audit_records('bad',h,r,f)
        except AssertionError:pass
        else:raise AssertionError(k)
        finally:obj[k]-=1
    assert [d for a,b in windows[:3] for d in range(a,b+1)]==list(range(120,180))
    for bad in [r[:-1],r[:1]+r[:-1]]:
        try:days(bad,8)
        except AssertionError:continue
        raise AssertionError()
    assert min(combined([[2,5],[7,4]]))==9
    t=dict(dest='A',departure_day=120,eta=122,jobs=[dict(reward=2)]*2,fare=dict(total=3))
    assert settled(t,121)==None and settled(t,122)==1 and 10-3+4==10+settled(t,122)
    assert overlap(t,dict(t,departure_day=121)) and not overlap(t,dict(t,departure_day=122,eta=124))
    assert waiting('wait',True) and not waiting('wait',False) and not waiting('loaded',True)
    assert [convert(122,[124],130,x) for x in (121,123,124)]==['moving','censored',2]
    assert convert(122,[125],123,130)=='miss'
    assert household(dict(current=dict(wanted=4,normal=2,substituted=1,unmet=1),deferred=dict(old=4,accrued=1,closing=2,repaid=2,decay=1,discard_open=0,discard_close=0)))==(.75,1)
    assert inputs(dict(desired=4,used=3,unmet=1))==.75 and ratio(0,0)==None
    b=dict(pid='P',qty=3,side='buy',price=16,registered=True)
    note=dict(status='known',observed_day=120,received_day=127,rows=dict(a=b,b=b))
    def probe(d,n):return opportunity(d,25,{'P':[10,n,1]},note,.1,[[4,1]]*3)
    assert probe(126,2)==probe(134,2)==None and probe(127,0)=={'P':None}
    assert len(probe(127,4))==1 and probe(127,4)['P'][1]==2 and probe(127,4)['P'][0]>0
    b['price']=12
    assert probe(127,4)['P'][0]<0
    for a in r:
        y=a['detail']
        for g in y['classes'].values():
            for v in g.values():household(v)
        for recipe in y['industry']['recipes'].values():
            for v in recipe['inputs'].values():inputs(v)
    print('U0 OK')
if __name__=='__main__':cases(Path(sys.argv[1]))
