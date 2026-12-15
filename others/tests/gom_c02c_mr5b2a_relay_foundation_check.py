"""Replay the controlled MR4 contract and reconcile every account and product."""
import csv
import json
import sys
from collections import Counter,defaultdict
from pathlib import Path
from statistics import median
from gom_c02c_mr3_regional_price_check import market_geography, Definition, CREATED, CONSUMED, COSTS

ranks,_,roads = market_geography()
sizes = {k:int(v['carry_size']) for k,v in Definition().products.items()}
with open('data/warehouses.csv', encoding='utf-8-sig') as stream:
    hubs = {r['city_id']:r for r in csv.DictReader(stream)}
src,hub,dest = 'RE0009','RE0012','RE0014'
path = [src,'RE0010',hub,'RE0011',dest]
pid = 'PR007'


def eq(actual,expected):
    assert abs(actual-expected)<1e-7,(actual,expected)


def accounts(row):
    f = row['funds']
    assert not f['treasury']
    result = Counter({('player','YOU'):f['player']})
    for k in ('private','public'):
        assert set(f[k])==set(ranks)
        for city,value in f[k].items():
            result['city_'+k,city]=value
    for a in row['fleet']:
        result['npc',a['id']]=a['cash']
    assert len(result)==58 and min(result.values())>=0
    return result


def physical(row):
    goods = Counter()
    claims = {}
    cash = sum(accounts(row).values())
    for items in row['stock'].values():
        for product,(free,assigned,protected,qty) in items.items():
            eq(free+sum(assigned.values()),qty)
            assert free>=-1e-8 and protected<=free+1e-8
            goods[product]+=qty
    for k,(_,n,_,_) in row['book'].items():
        c,_,product,side = k.split('/')
        if side=='sell':
            free,_,protected,_ = row['stock'][c][product]
            assert n<=free-protected+1e-8
    jobs = list(row['bg'].values())
    for a in row['fleet']+[row['player']]:
        goods.update(a['cargo'])
        jobs.extend(a.get('carrier_job',{}).get('jobs',[]))
    for j in jobs:
        goods[j['pid']]+=j['quantity']
        cash+=j['reserved_goods']+j.get('reserved_reward',0)
        eq(j['reserved_goods'],j['quantity']*j['ask'])
    for p in row['contracts'].values():
        cash+=sum(p['cash'].values())
        if p['state']!='delivered':
            goods[p['pid']]+=p['quantity']
            jobs.append(p)
    for j in jobs:
        k=str(j['job_id'])
        assert k not in claims
        claims[k]=dict(id=j['job_id'],city=j['dest'],key=j['buy'],buy_id=j['buy_id'],
                       purpose=j['purpose'],pid=j['pid'],eta=j['eta'],remaining=j['quantity'],state='reserved')
    assert row['receipts']==claims
    eq(cash,94700)
    return goods


def transfer(money,source,target,amount):
    money[tuple(source[:2])]-=amount
    money[tuple(target[:2])]+=amount


def travel(money,actor,r):
    transfer(money,('npc',actor),('city_private',r['dest']),r['travel'])
    transfer(money,('npc',actor),('city_public',r['dest']),r['tax']+r['toll'])


def other_activity(row,money):
    for j in row['shipment']['jobs']:
        money[tuple(j['payer'][:2])]-=j['goods']
    for j in row['received']['jobs']:
        money['city_private',j['src']]+=j['goods']
    for e in row['arrivals']:
        for j in e['trip']['jobs']:
            money['city_private',j['src']]+=j['goods']
            money['npc',e['actor']]+=j['reward']
    for e in row['npc']:
        a = e['actor']
        if 'trip' in e:
            travel(money,a,e['trip']['fare'])
            for j in e['trip']['jobs']:
                money[tuple(j['payer'][:2])]-=j['goods']
                money[tuple(j['reward_payer'][:2])]-=j['reward']
        elif 'edge' in e:
            travel(money,a,e)
        elif 'side' in e:
            if e['side']=='sell':
                transfer(money,('npc',a),('city_private',e['city']),e['gross'])
            else:
                transfer(money,e['payer'],('npc',a),e['gross'])
                transfer(money,('npc',a),('city_public',e['city']),e['tax'])


def check(name,header,rows,footer):
    initial = header['initial']
    delay = 2 if name=='delay' else 0
    end = 126+delay
    assert footer==dict(complete=True,day=end,rng=197902706) and len(rows)==end-118
    money,goods = accounts(initial),physical(initial)
    first=rows[0]['contracts']['1']
    assert first['request']['path']==path and first['quantity']==1 and first['pid']==pid
    assert first['buy']==dest+'/household/PR007/buy' and first['sell']==src+'/free/PR007/sell'
    for side,field in [('buy','bid'),('sell','ask')]:
        oid,n,price,issued = initial['book'][first[side]]
        assert (oid,price,issued)==(first[side+'_id'],first[field],first[side+'_day']) and n>=1
    price = first['ask']
    units = sizes[pid]
    daily = float(hubs[hub]['rate'])*units
    intervals = []
    due = 119
    sequence = []
    for i,(s,t) in enumerate(zip(path,path[1:])):
        actor = 'NPC03' if i<2 else 'NPC09'
        area = header['areas'][actor]
        assert max(area[s],area[t])<=3 and min(area[s],area[t])<3
        road = next(r for r in roads if {s,t}=={r['from'],r['to']})
        r = first['edges'][i]
        assert (r['edge'],r['dest'],r['days'])==(road['route_id'],t,road['days'])
        mult = COSTS['rank_multipliers'][ranks[t]]
        eq(r['travel'],2*road['days']*mult)
        eq(r['tax'],.05*units*mult)
        eq(r['toll'],road['toll'])
        eq(r['total'],r['travel']+r['tax']+r['toll'])
        sequence.append((due,['accept','depart','pickup','depart'][i]))
        intervals.append((due,due+road['days'],actor,i))
        due+=road['days']
        sequence.append((due,['arrive','deposit','arrive','deliver'][i]))
        if i==1 and delay:
            sequence.extend([(due,'wait'),(due+1,'rent'),(due+1,'wait'),(due+2,'rent')])
            due+=delay
    assert due==end and first['estimated']==126
    rewards = [3+.25*units*sum(b-a for a,b,actor,i in intervals if i//2==k) for k in (0,1)]
    assert price>sum(rewards)+daily*5 and price<=first['bid']
    holds = dict(goods=price,first=rewards[0],second=rewards[1],storage=daily*5)
    money['city_private',dest]-=price
    money['city_private',src]-=sum(rewards)+daily*5
    times=[]
    for day,row in enumerate(rows,119):
        assert row['day']==day
        if day>119:
            times.append(row['us'])
            other_activity(row,money)
            for items in row['flows'].values():
                for product,f in items.items():
                    goods[product]+=sum(f[k] for k in CREATED)-sum(f[k] for k in CONSUMED)
        p,=row['contracts'].values()
        assert p['edges']==first['edges'] and p['job_id']==1 and p['load']==units
        assert [(e['day'],e['event']) for e in row['events']]==[(d,e) for d,e in sequence if d<=day]
        for start,until,actor,i in intervals:
            if start==day:
                travel(money,actor,first['edges'][i])
            if start<=day<until:
                a=next(a for a in row['fleet'] if a['id']==actor)
                assert a['enroute'] and (a['city'],a['dest'],a['arrival_day'])==(path[i],path[i+1],until)
                assert p['index']==i and p['holder']==actor and p['state']=='moving' and not a['cargo']
        if day==123:
            money['npc','NPC03']+=holds['first']
            holds['first']=0
        if 123<day<=123+delay:
            money['city_private',hub]+=daily
            holds['storage']-=daily
        if day==123+delay:
            money['city_private',src]+=holds['storage']
            eq(p['refund'],holds['storage'])
            holds['storage']=0
        if day==end:
            money['city_private',src]+=price
            money['npc','NPC09']+=holds['second']
            holds['goods']=holds['second']=0
            assert p['state']=='delivered' and not p['holder'] and all(j['done'] for j in p['jobs'])
            assert row['morning']['stock'][dest][pid][1]['household']>=1
        stored = 123<=day<123+delay
        assert p['charged']==max(0,min(delay,day-123))
        if stored:
            assert p['state']=='stored' and p['holder']==p['warehouse_id']
        assert p['eta']==(126 if day<123 else None if stored else end)
        limit=int(hubs[hub]['capacity'])
        assert row['capacity']==dict(limit=limit,used=units*stored,reserved=units*(day<123),
                                     free=limit-units*(day<123+delay))
        for k,v in holds.items():
            eq(p['cash'][k],v)
        for k,v in accounts(row).items():
            eq(v,money[k])
        actual=physical(row)
        for k in actual.keys()|goods.keys():
            eq(actual[k],goods[k])
    print(name,'OK',end,'us median/max',median(times),max(times),'scans',sum(e['scans'] for e in rows[-1]['events']))


def read(file):
    with file.open() as stream:
        header,*rows,footer=map(json.loads,stream)
    return header,rows,footer


if __name__=='__main__':
    root=Path(sys.argv[1])
    for name in ('delay','normal'):
        check(name,*read(root/(name+'.jsonl')))
    _,fast,footer=read(root/'fast.jsonl')
    assert footer==dict(complete=True,day=126,rng=197902706)
    for a,b in zip(fast,read(root/'normal.jsonl')[1],strict=True):
        assert a['digest']==b['digest'] and a['contracts']==b['contracts']
    print('audit parity OK')
    header,rows,footer=read(root/'delay.jsonl')
    sample=rows[4]
    parent=sample['contracts']['1']
    for obj,key in [(parent,'eta'),(parent,'quantity'),(sample['fleet'][0],'cash'),
                    (parent['cash'],'second'),(parent,'charged'),(sample['capacity'],'used'),
                    (rows[0]['contracts']['1']['edges'][0],'days')]:
        old=obj[key]
        obj[key]=(old or 0)+1
        try:
            check('delay',header,rows,footer)
        except AssertionError:
            pass
        else:
            raise AssertionError(key)
        finally:
            obj[key]=old
    print('tamper rejection OK')
    with (root/'events.csv').open('w',newline='') as out:
        writer=csv.writer(out,lineterminator='\n')
        cols=['day','serial','event','actor','state','holder','slot','eta','wait','charged','scans']
        pockets=['goods','first','second','storage']
        writer.writerow(['scenario']+cols+pockets)
        for name in ['normal','delay']:
            for event in read(root/(name+'.jsonl'))[1][-1]['events']:
                writer.writerow([name]+[event[k] for k in cols]+[round(event['cash'][k],6) for k in pockets])
