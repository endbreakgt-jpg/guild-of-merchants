"""Run with assertions enabled. Compare raw JSONL, retaining all state fields."""
import csv, hashlib, json, sys
from collections import Counter,defaultdict
from pathlib import Path
from gom_c02c_mr5b2d_logistics_evaluation_check import audit,days,accounts,eq
from gom_c02c_mr5b2c_relay_profit_check import price_edge,roads,sizes

PREFIX=Path(__file__).stem.removesuffix('_check')
MODES=['off','reposition_v1','placement_v1','both_v1']
HOMES=dict(zip(['NPC01','NPC03','NPC05','NPC07','NPC08','NPC09'],
               ['RE0001','RE0009','RE0016','RE0020','RE0023','RE0012']))
OMIT={'session','us','usec','usec_search','usec_quote','match_usec','elapsed'}


def compare(a,b,n,omit=()):
    def read(line):
        return json.loads(line,object_hook=lambda d:{k:v for k,v in d.items() if k not in ignored})
    ignored=OMIT.union(omit)
    with a.open() as left,b.open() as right:
        for index,(x,y) in enumerate(zip(left,right,strict=True)):
            u,v=read(x),read(y)
            assert u==v,(index,[k for k in u if u[k]!=v.get(k)])
            if 0<index<=n:
                assert u['day']==119+index
    assert index==n+1 and u==dict(complete=True,day=119+n,rng=197902706)
    print('equal',a.name,b.name,n,u)


def placement(h,mode):
    initial=h['initial']
    info=initial['launch']
    assert info['mode']==mode and h['homes']==HOMES
    net={}
    for c,items in info['nominal'].items():
        net[c]={p:r['s']-(r['i']+r['h']+r['b']+r['p']) for p,r in items.items()}
    adj=defaultdict(set)
    for r in roads:
        adj[r['from']].add(r['to'])
        adj[r['to']].add(r['from'])
    result={}
    scores={}
    for i,home in HOMES.items():
        dist={home:0}
        for depth in range(3):
            for c in list(dist):
                for dest in adj[c]:
                    dist.setdefault(dest,depth+1)
        assert dist==h['areas'][i]
        group=[]
        for y in sorted(dist):
            if dist[y]>=3:
                continue
            pairs={(p,z) for p,s in net[y].items() for z in adj[y] if s>0>net[z][p]}
            unused=y not in result.values()
            group.append(dict(city=y,unused=int(unused),pairs=len(pairs),products=len({p for p,z in pairs}),
                              degree=len(adj[y]),fallback=int(not pairs and unused and y==home)))
        group.sort(key=lambda r:(-r['unused'],-r['pairs'],-r['products'],-r['degree'],-r['fallback'],r['city']))
        chosen=group[0]
        if not chosen['pairs']:
            chosen=next((r for r in group if r['fallback']),chosen)
        result[i]=chosen['city']
        scores[i]=dict(rows=group,duplicate_core_exhausted=not chosen['unused'])
    if mode in MODES[2:]:
        assert info['placement']==dict(starts=result,scores=scores)
    else:
        assert not info['placement']
        result=HOMES
    starts={**result,'NPC02':'RE0002','NPC04':'RE0010','NPC06':'RE0017'}
    assert info['visits']=={i:[c] for i,c in starts.items()}
    assert [a['id'] for a in initial['fleet']]==sorted(starts)
    for a in initial['fleet']:
        assert (a['city'],a['cash'],a['cap'])==(starts[a['id']],200,30)
    return scores,result


def transport(rows):
    """Rebuild physical arrival schedules from starts and road master."""
    durations={r['route_id']:r['days'] for r in roads}
    active={}
    background={}
    for row in rows:
        day=row['day']
        expected={i:t for i,t in active.items() if t['eta']==day}
        assert len(row['arrivals'])==len(expected)
        for event in row['arrivals']:
            i=event['actor']
            old=active.pop(i)
            assert old==expected[i]
            paid=[dict(j,reserved_goods=0,reserved_reward=0) for j in old['jobs']]
            assert event['trip']==dict(old,jobs=paid)
        for event in row['npc']:
            if 'trip' not in event:
                continue
            t=event['trip']
            i=t['actor']
            assert i not in active and t['departure_day']==day and i==event['actor']
            assert t['eta']==day+durations[t['fare']['edge']]
            assert all(j['eta']==t['eta'] and j['actor']==i for j in t['jobs'])
            active[i]=t
        assert {a['id']:a['carrier_job'] for a in row['fleet'] if 'carrier_job' in a}==active
        for a in row['fleet']:
            if a['id'] in active:
                t=active[a['id']]
                assert a['enroute'] and (a['city'],a['dest'],a['arrival_day'])==(t['src'],t['dest'],t['eta'])
        for job in row['shipment']['jobs']:
            key=str(job['job_id'])
            assert key not in background and job['departure_day']==day-1
            assert job['eta']==day-1+durations[job['route']]
            background[key]=job
        for job in row['received']['jobs']:
            old=background.pop(str(job['job_id']))
            assert old['eta']==day and all(old[k]==job[k] for k in ('src','dest','quantity','pid','goods'))
        assert row['bg']==background and all(j['eta']>day for j in background.values())


def check(file,n,mode=None):
    h,rows,f=audit(file)
    days(rows,n)
    transport(rows)
    assert h['initial']['day']==119 and h['profit']=='guard_v1' and h['auto'] and float(h['scale'])==.025
    assert h['seed']==40401 and h['homes']==HOMES
    ids=[a['id'] for a in h['initial']['fleet']]
    assert len(ids)==9 and ids==sorted(ids)
    if mode:
        placement(h,mode)
    for k,r in enumerate(rows):
        shift=k%9
        assert [e['actor'] for e in r['decisions']]==ids[shift:]+ids[:shift]
        assert (r['player']['city'],r['player']['cash'],r['player']['cap'])==('RE0001',500,40)
        trips={e['actor']:e['trip'] for e in r['npc'] if 'trip' in e}
        assert len(trips)==sum('trip' in e for e in r['npc'])
        for e in r['decisions']:
            i=e['actor']
            if i not in HOMES:
                continue
            p=e.get('position')
            eligible='relay' in e and e['reason']!='relay_accepted' and not e.get('plan',{}).get('cart')
            assert bool(p)==(mode in (MODES[1],MODES[3]) and eligible)
            if not p:
                continue
            assert p['paths']==p['known']+p['missing']
            assert sum(p['excluded'].values())<=p['known']
            if not p['best']:
                assert e['reason']==e['plan']['reason']
                continue
            t=trips[i]
            b=p['best']
            assert e['reason']=='reposition' and not t['jobs'] and t['fare']==b['empty']
            assert t['dest']==b['y'] and h['areas'][i][b['y']]<3
            assert len({x['pid'] for x in b['cart']})==len(b['cart'])
            units=sum(x['quantity']*sizes[x['pid']] for x in b['cart'])
            assert 0<units<=30
            price_edge(b['loaded'],b['y'],b['z'],units,h['areas'][i])
            reward=3*len(b['cart'])+.25*units*b['loaded']['days']
            eq(reward,b['reward'])
            eq(b['net'],reward-b['empty']['total']-b['loaded']['total'])
            assert b['net']>0 and b['days']==b['empty']['days']+b['loaded']['days']
    return h,rows


def short(d):
    compare(d/'R1.jsonl',d/'quiet.jsonl',8,{'position'})
    count=Counter(t for _,t,_ in map(json.loads,(d/'R1.jsonl.obs').open()))
    print(count)
    assert count['forecast']==count['calendar']==1296 and count['turn']==72 and count['issued']==9
    assert count['consume']==count['sub']==8
    starts=[]
    for k,mode in enumerate(MODES):
        h,rows=check(d/f'R{k}.jsonl',8,mode)
        starts.append(h['initial'])
        if k==1:
            assert count['direct']==sum('plan' in e for r in rows for e in r['decisions'] if e['actor'] in HOMES)
    for a,b in ((0,1),(2,3)):
        for i in (a,b):
            starts[i]['launch'].pop('mode')
        assert starts[a]==starts[b]
    print('initial differences',[k for k in starts[0] if starts[0][k]!=starts[2][k]])
    for i in (0,2):
        for a in starts[i]['fleet']:
            if a['id'] in HOMES:
                a.pop('city')
        for key in ('digest','launch'):
            starts[i].pop(key)
    assert starts[0]==starts[2]


if __name__=='__main__':
    assert __debug__
    d=Path(sys.argv[1])
    if sys.argv[2]=='short':
        short(d)
    else:
        compare(d/'old.jsonl',d/'new.jsonl',120)
        for label in ('old','new'):
            check(d/(label+'.jsonl'),120)
