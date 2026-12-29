"""Independent physical, financial and assignment reconciliation for autonomous relay."""
import csv
import json
import sys
from collections import Counter
from pathlib import Path
from statistics import median
from gom_c02c_mr5b2a_relay_foundation_check import (
    accounts,physical,other_activity,eq,transfer,ranks,roads,sizes,hubs,CREATED,CONSUMED,COSTS)


def price_edge(fare,src,dst,units,area):
    road=next(r for r in roads if {r['from'],r['to']}=={src,dst})
    assert fare['edge']==road['route_id'] and fare['dest']==dst and fare['days']==road['days']
    assert max(area[src],area[dst])<=3 and min(area[src],area[dst])<3
    mult=COSTS['rank_multipliers'][ranks[dst]]
    eq(fare['travel'],2*road['days']*mult)
    eq(fare['tax'],.05*units*mult)
    eq(fare['toll'],road['toll'])
    eq(fare['total'],fare['travel']+fare['tax']+fare['toll'])


def terms(p,h):
    path=p['request']['path']
    assert len(set(path))==len(path) and 3<=len(path)<=6 and path[0]==p['src'] and path[-1]==p['dest']
    assert not any({r['from'],r['to']}=={p['src'],p['dest']} for r in roads)
    cut=path.index(p['hub'])
    assert p['jobs'][0]['end']==p['jobs'][1]['start']==cut
    units=sizes[p['pid']]*p['quantity']
    assert p['load']==units
    assert p['jobs'][0]['actor']!=p['jobs'][1]['actor']
    for i,(a,b) in enumerate(zip(path,path[1:])):
        price_edge(p['edges'][i],a,b,units,h['areas'][p['jobs'][0 if i<cut else 1]['actor']])
    rear=p['jobs'][1]
    empty=rear.get('empty_path',[p['hub']])
    assert len(set(empty))==len(empty) and empty[-1]==p['hub']
    for i,(a,b) in enumerate(zip(empty,empty[1:])):
        price_edge(rear.get('empty_edges',[])[i],a,b,0,h['areas'][rear['actor']])
    assert rear.get('empty_days',0)==sum(r['days'] for r in rear.get('empty_edges',[]))
    eq(rear.get('empty_estimate',0),sum(r['total'] for r in rear.get('empty_edges',[])))
    for i,j in enumerate(p['jobs']):
        edges=p['edges'][j['start']:j['end']]
        assert j['days']==sum(r['days'] for r in edges)
        eq(j['estimate'],sum(r['total'] for r in edges))
        old=3+.25*units*j['days']
        price=p['price']
        mode=h.get('profit','off')
        cost=j['estimate']+j.get('empty_estimate',0)
        days=j['days']+(max(p['jobs'][0]['days'],rear['empty_days']) if i else 0)
        reward=max(old,cost+.25*days) if mode=='floor_v1' else old
        eq(price[['first','second'][i]],reward)
        if mode!='off':
            assert price['mode']==mode and reward>=cost
            eq(price['old'][i],old)
            eq(price['travel'][i],cost)
            assert price['duration'][i]==days
            assert price['waiting']==max(0,p['jobs'][0]['days']-rear['empty_days'])
            assert price['storage_days']==max(0,rear['empty_days']-p['jobs'][0]['days'])
    assert rear.get('empty_days',0)<=p['jobs'][0]['days']+5
    assert p['estimated']==p['day']+max(p['jobs'][0]['days'],rear.get('empty_days',0))+rear['days']
    eq(p['price']['goods'],p['ask']*p['quantity'])
    eq(p['price']['storage'],units*float(hubs[p['hub']]['rate'])*5)
    costs=sum(p['price'][k] for k in ('first','second','storage'))
    eq(p['price']['costs'],costs)
    assert p['price']['goods']<=p['bid']*p['quantity']+1e-9
    if p['request']['origin']=='buy':
        assert p['payer']==p['cost_payer'] and p['price']['goods']+costs<=p['bid']*p['quantity']+1e-9
    else:
        assert p['cost_payer']==['city_private',p['src'],''] and p['price']['goods']>costs
    if h.get("profit","off")!="off":
        obs=p["observation"]
        eq(p["ask"],obs["ask"])
        assert obs["bid"]<=p["bid"]+1e-9
        assert p["request"]["origin"]==obs["request"]["origin"]
        assert 0<p["quantity"]==p["request"]["quantity"]<=obs["request"]["quantity"]
        due=p["price"]["goods"]
        if p["request"]["origin"]=="buy":
            due+=costs
        assert due<=obs["bid"]*p["quantity"]+1e-9
    if 'observation' not in p:
        return
    obs=p['observation']
    assert obs['received']<=p['day'] and 0<=p['day']-obs['observed']<14
    assert (obs['buy_id'],obs['sell_id'])==(p['buy_id'],p['sell_id'])
    assert p['quantity']<=obs['request']['quantity']


def audit(file):
    h,*rows,footer=map(json.loads,file.open())
    return audit_records(file.name,h,rows,footer)


def audit_records(name,h,rows,footer):
    assert footer['complete'] and footer['day']==rows[-1]['day'] and footer['rng']==197902706
    money=accounts(h['initial'])
    goods=physical(h['initial'])
    prev=h['initial']
    counts=Counter()
    timings=[]
    ledgers={}
    schedules={}
    counts_by=Counter()
    travel_spent=Counter()
    empty_spent=Counter()
    last_charged={}
    depot_days={}
    pickups={}
    unpaid=Counter()
    extension_paid=Counter()
    for row in rows:
        assert row['day'] in (prev['day'],prev['day']+1)
        other_activity(row,money)
        for event in row['npc']:
            if 'trip' not in event:
                continue
            t=event['trip']
            units=sum(sizes[j['pid']]*j['quantity'] for j in t['jobs'])
            assert units==t['load_used']
            price_edge(t['fare'],t['src'],t['dest'],units,h['areas'][t['actor']])
            pay=0
            for j in t['jobs']:
                reward=3+.25*sizes[j['pid']]*j['quantity']*t['fare']['days']
                eq(j['reward'],reward)
                pay+=reward
                eq(j['goods'],j['ask']*j['quantity'])
                assert j['goods']+(reward if j['origin']=='buy' else 0)<=j['bid']*j['quantity']+1e-8
                if j['origin']=='sell':
                    assert j['goods']>reward
            if units and h.get('profit','off')!='off':
                assert pay>=t['fare']['total']-1e-8
        for a,b,n,_ in row.get('fixture_legs',[]):
            transfer(money,a,b,n)
        for items in row['flows'].values():
            for product,f in items.items():
                goods[product]+=sum(f[k] for k in CREATED)-sum(f[k] for k in CONSUMED)
        previous_eta={k:p['eta'] for k,p in prev['contracts'].items()}
        for e in row['events'][len(prev['events']):]:
            assert e['day']==row['day']
            p=row['contracts'][str(e['id'])]
            pockets=ledgers.setdefault(str(e['id']),Counter())
            # Reconstruct cash by applying the actual double-entry legs, separately from reported balances.
            for a,b,n,kind in e['legs']:
                assert n>=0
                for sign,ref in [(-1,a),(1,b)]:
                    if ref[0]=='escrow':
                        assert ref[1]==f"mr5b2a:{e['id']}" and ref[2] in p['cash']
                        pockets[ref[2]]+=sign*n
                    else:
                        money[tuple(ref[:2])]+=sign*n
                assert min(pockets.values(),default=0)>=-1e-7
            for key,value in e['cash'].items():
                eq(value,pockets[key])
            event=e['event']
            if 'empty_path' in p['jobs'][1] and e['arrears']:
                assert e['eta'] is None and e['receipt']['eta'] is None
            pid=str(e['id'])
            # All ETA transitions of an accepted parent go through one replan,
            # and the event's receipt snapshot is the one committed with it.
            if pid in previous_eta and e['eta']!=previous_eta[pid]:
                assert e['scans']>=1 and e['receipt']['eta']==e['eta']
            previous_eta[pid]=e['eta']
            counts_by[pid,event]+=1
            if event in ('accept','deposit','pickup','deliver'):
                assert counts_by[pid,event]==1
            if event=='rent':
                assert e['day']==last_charged.get(pid,depot_days[pid])+1
                last_charged[pid]=e['day']
                assert e['charged']==e['day']-depot_days[pid]
                if e['charged']>5:
                    unpaid[pid]+=p['load']*p['rate']
                    paid=sum(n for a,b,n,k in e['legs'] if k=='relay_extension')
                    unpaid[pid]-=paid
                    extension_paid[pid]+=paid
                eq(sum(debt['due'] for debt in e['arrears']),unpaid[pid])
            if event=='accept':
                terms(p,h)
                for k in ('goods','first','second','storage'):
                    eq(pockets[k],p['price'][k])
            if event in ('accept','depart','pickup'):
                actor=p['jobs'][0 if e['index']<p['jobs'][0]['end'] else 1]['actor']
                fare=p['edges'][e['index']]
                eq(sum(n for a,b,n,k in e['legs'] if a[:2]==['npc',actor] and k.startswith('mr4_')),fare['total'])
                schedules[pid,'cargo']=e['day']+fare['days']
                travel_spent[pid,actor]+=fare['total']
            if event=='empty_depart' or (event=='accept' and p['jobs'][1].get('empty_edges',[])):
                j=p['jobs'][1]
                fare=j['empty_edges'][e['rear_index']]
                eq(sum(n for a,b,n,k in e['legs'] if a[:2]==['npc',j['actor']] and k.startswith('relay_reposition')),fare['total'])
                schedules[pid,'empty']=e['day']+fare['days']
                empty_spent[pid]+=fare['total']
            if event in ('arrive','deposit','deliver'):
                assert schedules.pop((pid,'cargo'))==e['day']
            if event=='empty_arrive':
                assert schedules.pop((pid,'empty'))==e['day']
            if event=='deposit':
                depot_days[pid]=e['day']
                eq(pockets['first'],0)
                assert e['holder']==p['warehouse_id'] and e['slot']=='occupied'
            if event=='pickup':
                pickups[pid]=e['day']
                assert e['charged']==e['day']-depot_days[pid]
                eq(sum(n for a,b,n,k in e['legs'] if k=='relay_refund'),p['refund'])
            if event=='deliver':
                eq(sum(n for a,b,n,k in e['legs'] if k=='relay_goods'),p['price']['goods'])
                assert e['holder']=='' and e['slot']=='released'
                eq(sum(pockets.values()),0)
            counts[event]+=1
        seen=set()
        caps=Counter()
        fleet={a['id']:a for a in row['fleet']}
        for k,p in row['contracts'].items():
            for pocket,n in p['cash'].items():
                eq(ledgers[k][pocket],n)
            for j in p['jobs']:
                eq(j['spent'],travel_spent[k,j['actor']])
            eq(p['jobs'][1].get('empty_spent',0),empty_spent[k])
            eq(sum(debt['due'] for debt in p['arrears']),unpaid[k])
            eq(p['extra_paid'],extension_paid[k])
            if p['state']=='moving':
                assert p['until']==schedules[k,'cargo']
                if 'empty_path' in p['jobs'][1] and p['eta'] is not None:
                    if p['leg']==0:
                        hday=p['until']+sum(e['days'] for e in p['edges'][p['index']+1:p['jobs'][0]['end']])
                        assert p['eta']==max(hday,p['jobs'][1]['hub_eta'])+p['jobs'][1]['days']
                    else:
                        assert p['eta']==p['until']+sum(e['days'] for e in p['edges'][p['index']+1:])
            if p['slot']!='released':
                caps[p['hub']]+=p['load']
            if p['state']=='delivered':
                assert all(j['done'] for j in p['jobs'])
                continue
            for i,j in enumerate(p['jobs']):
                if j['done']:
                    continue
                actor=j['actor']
                assert actor not in seen
                seen.add(actor)
                a=fleet[actor]
                assert p['load']<=a['cap'] and not a['cargo'] and 'carrier_job' not in a
                if p['leg']==0 and i==1 and 'empty_path' not in j:
                    assert a['city']==p['hub'] and not a['enroute']
                elif p['leg']==0 and i==1:
                    assert a['city']==j['empty_path'][j['empty_index']]
                    moving=j['empty_state']=='moving'
                    assert a['enroute']==moving
                    if moving:
                        assert a['dest']==j['empty_path'][j['empty_index']+1] and a['arrival_day']==j['empty_until']
                    if j['empty_state']=='ready':
                        assert a['city']==p['hub']
                else:
                    assert a['city']==p['request']['path'][p['index']]
                    assert a['enroute']==(p['state']=='moving')
                    if a['enroute']:
                        assert a['dest']==p['edges'][p['index']]['dest'] and a['arrival_day']==p['until']
            if 'empty_path' in p['jobs'][1]:
                receipt=row['receipts'][k]
                assert receipt['eta']==p['eta']
                if p['arrears']:
                    assert p['state']=='stored' and p['eta'] is None
                if p['state']=='stored' and p['eta'] is not None:
                    assert p['eta']==max(row['day'],p['jobs'][1]['hub_eta'])+p['jobs'][1]['days']
                if row.get('debt_forecast') and k=='1':
                    forecast=row['debt_forecast']
                    expected={} if p['eta'] is None else {str(p['eta']-row['day']+1):p['quantity']}
                    assert forecast['scheduled']==expected
                    assert forecast['unknown']==(p['quantity'] if p['eta'] is None else 0)
                    assert forecast['valid']==(0 if p['eta'] is None else p['quantity'])
            if p['state']=='stored':
                assert p['holder']==p['warehouse_id']
            else:
                assert p['holder']==p['jobs'][p['leg']]['actor']
        assert row['capacity']['used']==sum(p['load'] for p in row['contracts'].values() if p['hub']=='RE0012' and p['slot']=='occupied')
        assert row['capacity']['reserved']==sum(p['load'] for p in row['contracts'].values() if p['hub']=='RE0012' and p['slot']=='reserved')
        assert row['capacity']['free']==row['capacity']['limit']-caps['RE0012']>=0
        for hub,cap in caps.items():
            assert cap<=int(hubs[hub]['capacity'])
        actual=physical(row)
        for key in actual.keys()|goods.keys():
            eq(actual[key],goods[key])
        for key,value in accounts(row).items():
            eq(value,money[key])
        timings.append(row['us'])
        prev=row
    print(name,'OK',footer,'events',dict(counts),'median/max us',median(timings),max(timings))
    return h,rows,footer


if __name__=='__main__':
    for f in sys.argv[1:]:
        h,rows,footer=audit(Path(f))
        for k,p in rows[-1]['contracts'].items():
            print(k,p['pid'],p['quantity'],p['request']['path'],p['jobs'][1].get('empty_path',[p['hub']]),
                  p['day'],p['estimated'],p.get('delivered'),p['state'],
                  [round(p['price'][key]-j['spent']-j.get('empty_spent',0),3) for key,j in zip(['first','second'],p['jobs'])])
