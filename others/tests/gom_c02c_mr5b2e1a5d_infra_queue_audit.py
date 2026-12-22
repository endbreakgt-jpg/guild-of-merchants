"""5d audit. Adapt the #101 edge and settlement replay to variable capacity."""
import csv
import hashlib
import json
import math
import sys
from pathlib import Path
from collections import Counter, defaultdict
from copy import deepcopy

from gom_c02c_mr5b2e1a5a_infra_audit import (
    prior, rate, goods, sizes, same, ledger, accounts, eq, route)
from gom_c02c_mr5b2e1a5a_infra_report import daily
from gom_c02c_mr5b2e1a5c_infra_evaluation_audit import clean, Escrow
from gom_c02c_mr5b2e1a5d_infra_queue_dispatch import replay as allocate, IRON, exclude

PREFIX = Path(__file__).with_name(Path(__file__).stem.removesuffix('audit'))


def save(suffix, rows):
    with Path(str(PREFIX)+suffix+'.csv').open('w', newline='') as f:
        fields = dict.fromkeys(k for row in rows for k in row)
        writer = csv.DictWriter(f, fields, lineterminator='\n')
        writer.writeheader()
        writer.writerows(rows)


def settings(mode):
    return dict(mode=mode.lower(), factor=2 if mode in ('I3','I5') else 1,
                preserve=mode in ('I4','I5'), threshold=7)


def read(folder, label, n):
    file = folder/(label+'.jsonl')
    log = file.with_suffix('.log').read_text()
    assert 'ERROR' not in log and 'autonomy PASS '+str(119+n) in log
    assert '4.3.stable.official.77dcf97d8' in log
    with file.open('rb') as stream:
        digest = hashlib.file_digest(stream,'sha256').hexdigest()
    if label=='I2':
        assert digest=='c2b47b3593cac23f173b2492cd74ab67cf5d584eedf3921c362c524eba86572b'
    with file.open() as stream:
        h,*rows,f = map(json.loads,stream)
    mode = 'I2' if label=='omit' else 'I'+label[-1]
    if label not in ('omit','I2'):
        assert h['initial']['launch']['queue']==settings(mode)
    assert h['master']['fingerprint']=='54073151a0c8e7370d060a405ea25db6dc1115ea89e16abfbd5e52f426dc8eb2'
    assert h['geo']=='a5d48411797cbb954e765ad8d50e1a61421dee33d68eb68caa5b17c0c9c44e55'
    assert f==dict(complete=True,day=119+n,rng=197902706)
    print(label,file.stat().st_size,digest,rows[-1]['digest'],f['rng'],flush=True)
    return h,rows,f


def replay(h,rows,n,mode):
    out = defaultdict(list)
    rule = settings(mode)
    ages, delays, jobs, arrivals = {}, Counter(), {}, {}
    escrow = Escrow()
    prior.days(rows,n)
    prev=h['initial']
    assert h['seed']==40401 and h['scale']=='infra8' and prev['day']==119 and not prev['bg']
    capacity = Counter()
    pending = {}
    seen = set()
    for r in rows:
        day,s,t = r['day'],r['shipment'],r['received']
        tag = dict(mode=mode,day=day,ship_day=day-1)
        assert s['day']==day-1==prev['day'] and t['day']==day
        old = capacity.copy()
        added = {k:v*rule['factor'] for k,v in rate.items()}
        for k,v in added.items():
            capacity[k] = min(max(80,7*v),capacity[k]+v)
        charged = capacity.copy()
        delayed,resumed = {},[]
        held, blocked, passes = set(), defaultdict(list), []
        incoming, outgoing, first, units = Counter(), Counter(), Counter(), Counter()

        def enter(j,k):
            assert k not in held
            for big in blocked[k]:
                assert big['size']>j['size']
                wait = day-1-big['wait_since']
                passes.append(dict(**tag,edge=k,large=big['job_id'],small=j['job_id'],wait=wait,
                                   ticks=capacity[k],threshold=int(wait>=7)))
            units[k]+=j['size']*8
            capacity[k]-=j['size']*8

        waiting = [j for j in pending.values() if j['state']=='waiting']
        for j in sorted(waiting,key=lambda j:(j['wait_since'],j['contract'],j['job_id'])):
            p,i = j['path'],j['index']
            k = p['edges'][i]
            if k not in held and capacity[k]>=8*j['size']:
                enter(j,k)
                outgoing[k]+=1
                resumed.append(j['job_id'])
                j.update(state='transit',entered=day-1,edge_eta=day-1+p['lengths'][i])
            else:
                if rule['preserve'] and day-1-j['wait_since']>=7:
                    held.add(k)
                blocked[k].append(j)
                delays[j['job_id']]+=1
                j['eta'] += 1
                delayed[str(j['job_id'])] = j['eta']
        assert delayed==s['delayed'] and resumed==s['resumed']
        after = capacity.copy()
        ages,iron = allocate(prev,s,ages,charged,after,held,tag,out)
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
            free,_,protected,_ = prev['stock'][j['src']][j['pid']]
            assert used[j['sell']]<=free-protected+1e-8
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
            jobs[j["job_id"]] = j
            first[p["edges"][0]] += 1
            enter(j,p["edges"][0])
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
                incoming[p["edges"][i+1]]+=1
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
        closing = Counter(j['path']['edges'][j['index']] for j in pending.values() if j['state']=='waiting')
        opening = Counter(j['path']['edges'][j['index']] for j in prev['bg'].values() if j['state']=='waiting')
        for k in sorted(rate):
            expiry = old[k]+added[k]-charged[k]
            assert expiry>=0 and old[k]+added[k]-expiry-units[k]==capacity[k]
            assert opening[k]+incoming[k]-outgoing[k]==closing[k]
            if k in held:
                assert after[k]==capacity[k] and not first[k]
            out['edges'].append(dict(**tag,edge=k,added=added[k],expired=expiry,used=units[k],
                held=int(k in held),saved=after[k] if k in held else 0,end_ticks=capacity[k],
                opening=opening[k],upstream=incoming[k],processed=outgoing[k],closing=closing[k],
                new=first[k],denied=len(blocked[k]),late=sum(day-1-j['wait_since']>=7 for j in blocked[k])))
        out['passes'].extend(passes)
        for j in t['jobs']:
            arrivals[j['job_id']]=day
        escrow.step(day,s['jobs'],t['jobs'],r['bg'],r['receipts'])
        detail=daily(mode,r)
        assert detail['sent']-detail['arrived']==len(pending)-len(prev['bg'])
        eq(sum(escrow.balance.values()),detail['held_goods'])
        assert sum(closing.values())==detail['waiting']
        entrants={x['small'] for x in passes}
        detail.update(iron,ship_day=day-1,morning=int(IRON in r['morning']['book']),
            pairs_passed=len(passes),pass_entries=len(entrants),late_pairs=sum(x['threshold'] for x in passes),
            late_entries=len({x['small'] for x in passes if x['threshold']}),
            oldest_wait=max((delays[j['job_id']] for j in pending.values()),default=0),
            pending20=sum(delays[j['job_id']]>=20 for j in pending.values()),
            held_edges=len(held),held_ticks=sum(after[k] for k in held),
            expired=sum(old[k]+added[k]-charged[k] for k in added))
        out['daily'].append(detail)
        prev=r
    for key,j in jobs.items():
        stop=arrivals.get(key)
        out['cargo'].append(dict(mode=mode,job=key,pid=j['pid'],src=j['src'],dest=j['dest'],
            purpose=j['purpose'],start=j['departure_day'],arrival=stop,
            elapsed=(stop or day)-j['departure_day'],wait=delays[key],goods=j['goods']))
    assert sum(delays.values())==sum(x['delayed'] for x in out['daily'])
    return out


def verify(folder, mode):
    h,rows,f=read(folder,mode,60)
    out=replay(h,rows,60,mode)
    ledger(h,rows,f)
    for name,table in out.items():
        if table:
            save(mode+'_'+name,table)
    print('PASS', mode, {k:sum(x[k] for x in out['daily']) for k in
          'sent arrived delayed pairs_passed pass_entries late_pairs held_edges morning bid iron_sent'.split()})


if __name__=='__main__':
    verify(Path(sys.argv[1]),sys.argv[2])
