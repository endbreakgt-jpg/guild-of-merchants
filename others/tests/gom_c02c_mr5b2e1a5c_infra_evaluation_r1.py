"""R1: compare archived I2 with the audited replacement and reconstruct queues."""
import hashlib
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path

from gom_c02c_mr5b2e1a5c_infra_evaluation_audit import audit, clean, close, save


def compare(old, new):
    with old.open('rb') as f:
        assert hashlib.file_digest(f, 'sha256').hexdigest() == (
            '87414c89a20b8606ece5d9a71d425699e7a1a18ab611c7fdea9926866f8a7598')
    result = []
    with old.open() as a, new.open() as b:
        for i, (left, right) in enumerate(zip(a, b, strict=True)):
            x, y = clean(left), clean(right)
            changes = sorted(k for k in x.keys() | y.keys()
                             if k not in x or k not in y or x[k] != y[k])
            if i == 0:
                x, y = x['initial'], y['initial']
            assert x['day'] == y['day'] == min(119+i, 179)
            result.append(dict(day=y['day'], old=x.get('digest'), new=y.get('digest'),
                               rng=y.get('rng'), changed=' '.join(changes)))
    assert len(result) == 62 and x == y == dict(complete=True, day=179, rng=197902706)
    save('r1_compare', result)
    print('First difference', next((r for r in result if r['changed']), None))


def edge(j):
    return j['path']['edges'][j['index']]


def trace(rows):
    # Resume attempts precede new dispatches. Both directions share edge capacity.
    ticks = Counter()
    previous = {}
    jobs = {}
    history = defaultdict(list)
    delays = Counter()
    passes = []
    flow = []
    paid = {}
    for row in rows:
        day = row['day']
        sent = row['shipment']
        bg = row['bg']
        for k, rate in audit.rate.items():
            ticks[k] = min(max(80, 7*rate), ticks[k]+rate)
        queue = sorted((j for j in previous.values() if j['state']=='waiting'),
                       key=lambda j: (j['wait_since'], j['contract'], j['job_id']))
        start = Counter(edge(j) for j in queue)
        blocked = defaultdict(list)
        exits = Counter()
        entries = Counter()
        direct = Counter()
        resumed = []

        def enter(j, kind):
            k = edge(j)
            jid = j['job_id']
            cost = j['size']*8
            assert ticks[k] >= cost
            for big, available in blocked[k]:
                assert big['size'] > j['size']
                passes.append(dict(day=day-1, edge=k, large=big['job_id'], large_pid=big['pid'],
                                   since=big['wait_since'], required=8*big['size'],
                                   available=available, before=ticks[k], small=jid,
                                   small_pid=j['pid'], used=cost, kind=kind))
            ticks[k] -= cost
            history[jid].append(dict(job=jid, day=day-1, action=kind, edge=k,
                                     city=j['path']['cities'][j['index']]))

        for j in queue:
            k = edge(j)
            jid = j['job_id']
            if ticks[k] < 8*j['size']:
                assert str(jid) in sent['delayed']
                blocked[k].append((j, ticks[k]))
                delays[jid] += 1
            else:
                resumed.append(jid)
                exits[k] += 1
                enter(j, 'resume')
        assert resumed == sent['resumed']
        for j in sent['jobs']:
            assert j['job_id'] not in jobs
            jobs[j['job_id']] = j
            direct[edge(j)] += 1
            enter(j, 'ship')
        assert dict(ticks) == sent['ticks']
        for jid, k, src, dest, _, _ in row['received']['edges']:
            final = dest == jobs[jid]['dest']
            history[jid].append(dict(job=jid, day=day, action='deliver' if final else 'queue',
                                     edge=k, city=dest))
            if final:
                paid[jid] = day
            else:
                entries[edge(bg[str(jid)])] += 1
        end = Counter(edge(j) for j in bg.values() if j['state']=='waiting')
        for k in sorted(ticks):
            assert start[k]+entries[k]-exits[k] == end[k] == entries[k]+len(blocked[k])
            flow.append(dict(day=day, edge=k, opening=start[k], upstream=entries[k],
                             resumed=exits[k], diff=entries[k]-exits[k], closing=end[k],
                             new_dispatch=direct[k], ticks=ticks[k]))
        previous = bg

    assert set(jobs) == set(paid) | set(map(int, previous))
    assert len(paid) + len(previous) == len(jobs)
    pending = []
    for key, j in previous.items():
        jid = j['job_id']
        i = j['index']
        waiting = j['state']=='waiting'
        age = day-j['departure_day']
        moving = 0 if waiting else day-j['entered']
        assert age == j['elapsed'] + moving + delays[jid]
        pending.append(dict(job=jid, pid=j['pid'], size=j['size'], src=j['src'], dest=j['dest'],
                            purpose=j['purpose'], shipped=j['departure_day'], age=age,
                            state=j['state'], edge=edge(j), origin=j['path']['cities'][i],
                            target=j['path']['cities'][i+1], wait=day-j['wait_since'] if waiting else 0,
                            total_wait=delays[jid], goods=j['reserved_goods'], freight=j['freight']))
    pending.sort(key=lambda j: (-j['age'], j['job']))
    close(sum(x['goods'] for x in pending), sum(j['goods'] for i,j in jobs.items() if i not in paid))
    save('r1_pending', pending)
    save('r1_history', [e for j in pending for e in history[j['job']]])
    save('r1_passes', passes)
    save('r1_flow', flow)
    roads = []
    for k in sorted(ticks):
        for lo, hi in ((120,139), (140,159), (160,179), (120,179)):
            part = [x for x in flow if x['edge']==k and lo<=x['day']<=hi]
            incoming = sum(x['upstream'] for x in part)
            outgoing = sum(x['resumed'] for x in part)
            assert part[-1]['closing']-part[0]['opening'] == incoming-outgoing
            roads.append(dict(edge=k, lo=lo, hi=hi, opening=part[0]['opening'],
                              upstream=incoming, resumed=outgoing, diff=incoming-outgoing,
                              closing=part[-1]['closing'], peak=max(x['closing'] for x in part),
                              skipped=sum(x['opening']-x['resumed'] for x in part),
                              new_dispatch=sum(x['new_dispatch'] for x in part)))
    assert sum(x['skipped'] for x in roads if x['hi']-x['lo']==59) == sum(delays.values())
    save('r1_edges', roads)
    groups = []
    for field in ('pid','edge','src','dest','wait','total_wait'):
        for value in sorted({x[field] for x in pending}):
            part = [x for x in pending if x[field]==value]
            groups.append(dict(group=field, value=value, units=len(part),
                               waiting=sum(j['state']=='waiting' for j in part),
                               goods=sum(j['goods'] for j in part), max_age=max(j['age'] for j in part)))
    save('r1_groups', groups)
    iron_key = 'RE0016/industry:RE0016:IRON/PR053/buy'
    iron = [i for i,j in jobs.items() if j['buy']==iron_key]
    # Spot sales have an observed destination purpose only at sale, not at purchase.
    coal = Counter()
    for r in rows:
        if iron_key in r['morning']['book']:
            coal['bid_days'] += 1
        for e in r['npc']:
            if e.get('side')=='buy' and e['key']==iron_key:
                coal['merchant'] += e['quantity']
        for event in r['arrivals']:
            for j in event['trip']['jobs']:
                if j['buy']==iron_key:
                    coal['direct'] += j['quantity']
        for j in r['contracts'].values():
            if j.get('delivered')==r['day'] and j['buy']==iron_key:
                coal['relay'] += j['quantity']
    save('r1_iron', [dict(morning_bid_days=coal['bid_days'], background_sent=len(iron), background_wait_days=sum(delays[i] for i in iron),
                          background_pending=sum(i not in paid for i in iron),
                          background_delivered=sum(i in paid for i in iron),
                          merchant=coal['merchant'], direct=coal['direct'], relay=coal['relay'])])
    print('pending',len(pending),'wait days',sum(delays.values()),'passes',len(passes),
          'large',len({x['large'] for x in passes}), 'small',len({x['small'] for x in passes}))


if __name__=='__main__':
    old, new = map(Path, sys.argv[1:])
    if str(old) != '-':
        compare(old, new)
    else:
        print('UNVERIFIED: archived I2 unavailable')
    with new.open() as stream:
        header, *rows, footer = map(json.loads, stream)
    assert not header['initial']['bg'] and header['scale']=='infra8'
    trace(rows)
