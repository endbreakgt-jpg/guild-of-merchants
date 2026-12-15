"""Independent schedule, graph, source, movement and paired-prefix checks."""
import csv
import hashlib
import json
import sys
from collections import Counter
from pathlib import Path
from functools import lru_cache

with open('data/routes.csv', encoding='utf-8-sig') as f:
    routes = {r['route_id']: r for r in csv.DictReader(f)}
shock = dict(edge='RT01', start=134, end=144, mode='rt01_v1')


@lru_cache(None)
def topology(closed):
    edges = set(routes) - ({'RT01'} if closed else set())
    adj = {f'RE{i:04}': [] for i in range(1,25)}
    dist = {a:{b:0 if a==b else 999 for b in adj} for a in adj}
    for k in edges:
        r = routes[k]
        a,b = r['from'],r['to']
        adj[a].append(b)
        adj[b].append(a)
        dist[a][b] = dist[b][a] = int(r['days'])
    for via in adj:
        for a in adj:
            for b in adj:
                dist[a][b] = min(dist[a][b],dist[a][via]+dist[via][b])
    assert max(max(x.values()) for x in dist.values()) < 999
    assert dist['RE0001']['RE0002'] == 2+closed
    return sorted(edges),{c:sorted(v) for c,v in adj.items()},dist


def graph(g, closed):
    edges,adj,dist = topology(closed)
    assert sorted(g['active']) == edges and g['distance'] == dist
    assert {c:sorted(v) for c,v in g['adj'].items()} == adj
    assert g['closed'] == g['regional_closed'] == (['RT01'] if closed else [])
    return g['price'],g['movement'],g['horizon']


def moves(f):
    for e in f['events']+f['npc']:
        if 'edge' in e:
            yield e['actor'],e['day'],e['city'],e,e['cargo']
        if 'trip' in e:
            t = e['trip']
            assert t['departure_day']==f['day'] and t['eta']==f['day']+t['fare']['days']
            cargo = Counter()
            for j in t['jobs']:
                cargo[j['pid']] += j['quantity']
            yield e['actor'],f['day'],t['src'],t['fare'],cargo
    for j in f['background'][0]['jobs']:
        r = routes[j['route']]
        yield 'BG',j['departure_day'],j['src'],dict(edge=j['route'],dest=j['dest'],
            days=int(r['days']),travel=0,tax=0,toll=0),{j['pid']:j['quantity']}


def departure(actor,day,src,fare,cargo,active):
    r = routes[fare['edge']]
    assert {src,fare['dest']} == {r['from'],r['to']} and fare['days']==int(r['days'])
    assert not (active and 134<=day<144 and fare['edge']=='RT01')


def clean(x):
    if isinstance(x,dict):
        return {k:clean(v) for k,v in x.items() if not k.endswith('usec')}
    if isinstance(x,list):
        return list(map(clean,x))
    return x


def read(path):
    with path.open() as f:
        h,*rows,end = map(json.loads,f)
    assert end == dict(complete=True,day=119+len(rows),rng=197902706)
    return h,rows


def check(raw):
    stamps = {}
    slots = []
    for name in ('S0','S1'):
        path = raw/(name+'.jsonl')
        info = json.loads((raw/'verified'/(name+'.json')).read_text())
        assert info['sha256']==hashlib.sha256(path.read_bytes()).hexdigest()
        h,rows = read(path)
        active = name=='S1'
        assert h['shock']==(shock if active else {}) and h['mode']=='D'
        assert h['scale']=='0.025' and h['seed']==40401 and len(rows)==45
        if not active:
            base,control = h,rows
        for k in ('areas','settings','meta','geo','scale_hash','digest','graph'):
            assert h[k]==base[k]
        stamps[False] = graph(h['graph'],False)
        counts = Counter()
        for d,f in enumerate(rows,120):
            assert d==f['day']
            closed = active and 134<=d<144
            assert f['road']['depart']==(['RT01'] if active and 135<=d<=144 else [])
            g = f['road']['graph']
            mark = graph(g,closed)
            assert stamps.setdefault(closed,mark)==mark
            assert f['book'].keys()==f['sources'].keys()
            for k,(kind,src,lead) in f['sources'].items():
                if kind in ('actual','structural'):
                    assert lead==1+g['distance'][k.split('/')[0]][src],(d,k,src,lead)
            for move in moves(f):
                departure(*move,active)
            counts.update(f['background'][0]['slots'])
            other = control[d-120]
            if d<134:
                assert f['digest']==other['digest']
            if d==134:
                assert clean(f['events'])==clean(other['events'])
                assert clean(f['background'][0])==clean(other['background'][0])
        assert counts.pop('RT01')==4-active
        slots.append(counts)
    assert slots[0]==slots[1]
    assert all(a!=b for a,b in zip(stamps[False][:2],stamps[True][:2]))
    print('paired PASS',stamps)


if __name__=='__main__':
    check(Path(sys.argv[1]))
