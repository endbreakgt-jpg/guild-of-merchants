"""Run from repository root with python3 -B, assertions enabled."""
import csv
import hashlib
import heapq
import json
import math
import sys
from collections import Counter, defaultdict
from copy import deepcopy
from pathlib import Path
from types import FunctionType

import gom_c02c_mr5b2c_relay_profit_check as relay
import gom_c02c_mr5b2e1a2_carrier_position_check as prior
from gom_c02c_mr5b2c_relay_profit_check import accounts, eq, roads, sizes

if not __debug__:
    raise RuntimeError('Assertions required')
goods = set(Path('data/economy_v1/mr/infra_goods.csv').read_text().splitlines()[1:])
assert goods == {'PR001','PR016','PR073','PR053','PR052','PR003','PR022','PR042'}
with open("data/economy_v1/cities.csv",encoding="utf-8-sig") as stream:
    ranks = {r["city_id"]:int(r["rank_candidate"]) for r in csv.DictReader(stream)}
graph = defaultdict(list)
rate = {}
for r in roads:
    a,b,k = r['from'],r['to'],r['route_id']
    graph[a].append((k,b,r['days']))
    graph[b].append((k,a,r['days']))
    rate[k] = ranks[a]+ranks[b]
assert len(rate)==30 and sum(rate.values())==246


def route(src,dest):
    q = [(0,0,[],[src],[])]
    seen = set()
    while q:
        days,n,edges,cities,lengths = heapq.heappop(q)
        c = cities[-1]
        if c==dest:
            return dict(days=days,edges=edges,cities=cities,lengths=lengths)
        if c in seen:
            continue
        seen.add(c)
        for k,other,t in graph[c]:
            heapq.heappush(q,(days+t,n+1,edges+[k],cities+[other],lengths+[t]))
    raise AssertionError('disconnected')


def physical(row):
    # Existing auditor counts the second escrow slot once per job.
    bg = {k:dict(j,reserved_reward=j['freight']) for k,j in row['bg'].items()}
    return relay.physical(dict(row,bg=bg))


def activity(row,money):
    relay.other_activity(row,money)
    for j in row['shipment']['jobs']:
        money[tuple(j['payer'][:2])] -= j['fee']
    for _,_,a,b,x,y in row['received']['edges']:
        money['city_private',a] += x
        money['city_private',b] += y


def ledger(h,rows,f):
    # Private namespace, no changes to previous audit modules or original rows.
    fn = relay.audit_records
    audit = FunctionType(fn.__code__,dict(fn.__globals__,physical=physical,other_activity=activity))
    audit('infra8',h,rows,f)
    prior.transport([dict(r,bg={},shipment={'jobs':[]},received={'jobs':[]}) for r in rows])
    prior.placement(h,'reposition_v1')


def same(actual,expected):
    assert actual.keys()==expected.keys()
    for k,v in expected.items():
        if isinstance(v,float):
            eq(actual[k],v)
        else:
            assert actual[k]==v,(k,actual[k],v)


def replay(h,rows,n):
    prior.days(rows,n)
    prev = h['initial']
    assert h['seed']==40401 and h['scale']=='infra8' and prev['day']==119 and not prev['bg']
    capacity = Counter()
    pending = {}
    seen = set()
    for r in rows:
        day,s,t = r['day'],r['shipment'],r['received']
        assert s['day']==day-1==prev['day'] and t['day']==day
        for k,v in rate.items():
            capacity[k] = min(max(80,7*v),capacity[k]+v)
        delayed,resumed = {},[]
        waiting = [j for j in pending.values() if j['state']=='waiting']
        for j in sorted(waiting,key=lambda j:(j['wait_since'],j['contract'],j['job_id'])):
            p,i = j['path'],j['index']
            k = p['edges'][i]
            if capacity[k]>=8*j['size']:
                capacity[k] -= 8*j['size']
                resumed.append(j['job_id'])
                j.update(state='transit',entered=day-1,edge_eta=day-1+p['lengths'][i])
            else:
                j['eta'] += 1
                delayed[str(j['job_id'])] = j['eta']
        assert delayed==s['delayed'] and resumed==s['resumed']
        used,paid,contracts = Counter(),Counter(),{}
        for j in s['jobs']:
            key = str(j['job_id'])
            assert key not in seen and j['quantity']==1 and j['pid'] in goods
            seen.add(key)
            p = route(j['src'],j['dest'])
            assert all(j['path'][k]==v for k,v in p.items())
            assert j['state']=='transit' and j['elapsed']==j['index']==0
            assert j['departure_day']==j['entered']==day-1 and j['edge_eta']==day-1+p['lengths'][0]
            assert j['eta']==day-1+p['days'] and j['size']==sizes[j['pid']]
            assert j['contract']==contracts.setdefault((j['buy'],j['sell']),j['job_id'])
            for side,field in [('sell','ask'),('buy','bid')]:
                addr = j[side]
                oid,count,price,_ = prev['book'][addr]
                assert j[side+'_id']==oid and j['pid']==addr.split('/')[2]
                eq(j[field],price)
                used[addr] += 1
                assert used[addr]<=count
            assert j['sell']=='/'.join([j['src'],'free',j['pid'],'sell'])
            assert j['buy']=='/'.join([j['dest'],j['purpose'],j['pid'],'buy'])
            free,_,held,_ = prev['stock'][j['src']][j['pid']]
            assert used[j['sell']]<=free-held+1e-8
            fee = .05*j['size']*math.sqrt(p['days'])
            for field in ('fee','freight'):
                eq(j[field],fee)
            eq(j['goods'],j['ask'])
            eq(j['reserved_goods'],j['ask'])
            assert j['ask']+fee<=j['bid']+1e-8
            payer = tuple(j['payer'][:2])
            assert payer==('city_public' if j['purpose']=='public' else 'city_private',j['dest'])
            paid[payer] += j['ask']+fee
            assert paid[payer]<=accounts(prev)[payer]+1e-8
            capacity[p['edges'][0]] -= 8*j['size']
            pending[key] = j.copy()
        assert min(capacity.values())>=0 and dict(capacity)==s['ticks']
        edges,arrived = [],[]
        for key,j in list(pending.items()):
            if j['state']=='waiting' or j['edge_eta']>day:
                continue
            assert j['edge_eta']==day
            p,i = j['path'],j['index']
            cost = j['fee']*p['lengths'][i]/p['days']
            edges.append([j['job_id'],p['edges'][i],*p['cities'][i:i+2],cost/2,cost/2])
            j['elapsed'] += p['lengths'][i]
            j['index'] += 1
            j['freight'] -= cost
            if i+1==len(p['edges']):
                assert j['eta']==day
                j.update(state='delivered',reserved_goods=0.0)
                arrived.append(pending.pop(key))
            else:
                j.update(state='waiting',wait_since=day)
        for a,b in zip(t['edges'],edges,strict=True):
            assert a[:4]==b[:4]
            eq(a[4],b[4])
            eq(a[5],b[5])
        for a,b in zip(t['jobs'],arrived,strict=True):
            same(a,b)
        assert pending.keys()==r['bg'].keys()
        for key,j in pending.items():
            same(r['bg'][key],j)
            assert j['eta']>day
        prev = r


def compare(a,b,n,light=False):
    def read(line):
        row = json.loads(line,object_hook=lambda d:{k:v for k,v in d.items()
                         if k not in prior.OMIT-{'elapsed'}})
        if 'detail' in row:
            row['detail'].pop('elapsed',None)
        return row
    with a.open() as left,b.open() as right:
        for i,(x,y) in enumerate(zip(left,right,strict=True)):
            u,v = read(x),read(y)
            if light and i<=n:
                if i==0:
                    u = {'initial':u['initial']}
                else:
                    for k in ('detail','npc','arrivals','flows','decisions','morning','projection'):
                        del u[k]
            assert u==v,(i,[k for k in u if u[k]!=v.get(k)])
    assert i==n+1 and u==dict(complete=True,day=119+n,rng=197902706)
    print('equal',a.name,b.name,n)


def negative(h,rows):
    def reject(bad):
        try:
            replay(h,bad,8)
        except AssertionError:
            return
        raise AssertionError('mutation not detected')
    reject(rows[1:])
    i = next(i for i,r in enumerate(rows) if r['bg'])
    for test in ('missing','duplicate','excess','balance'):
        bad = rows.copy()
        bad[i] = deepcopy(rows[i])
        s = bad[i]['shipment']
        bg = bad[i]['bg']
        if test=='missing':
            bg.popitem()
        elif test=='duplicate':
            s['jobs'].append(s['jobs'][0])
        elif test=='excess':
            s['ticks'][s['jobs'][0]['path']['edges'][0]] = -1
        else:
            next(iter(bg.values()))['freight'] += .01
        reject(bad)
    print('negative PASS 5')


def legacy(file,n):
    h,rows = prior.check(file,n,'reposition_v1')
    for i,r in enumerate(rows,1):
        s = r['shipment']
        assert s['ticks']=={k:i*v%80 for k,v in rate.items()}
        slots = {k:1 for k,v in rate.items() if (i-1)*v//80<i*v//80}
        assert s['slots']==slots
        if file.stem=='adj101':
            assert all(j['pid'] in goods for j in s['jobs'])
    return rows


def infra(file,n):
    with file.open() as stream:
        h,*rows,f = map(json.loads,stream)
    replay(h,rows,n)
    ledger(h,rows,f)
    if n==8:
        negative(h,rows)
    return rows


def run(d,mode):
    def log(label):
        return d/(label+'.jsonl')
    if mode=='short':
        compare(log('omit101'),log('leg101'),8)
        compare(log('infra102'),log('quiet102'),8)
        compare(log('infra102'),log('light102'),8,True)
        for label in ('omit101','leg101','adj101'):
            legacy(log(label),8)
        for label in ('infra102','quiet102'):
            infra(log(label),8)
    elif mode=='long':
        compare(log('old101'),log('new101'),120)
        for label in ('old101','new101'):
            legacy(log(label),120)
    elif mode in ('old101','new101'):
        legacy(log(mode),120)
    else:
        raise ValueError(mode)
    print(mode,'PASS')


if __name__=='__main__':
    run(Path(sys.argv[1]),sys.argv[2])
