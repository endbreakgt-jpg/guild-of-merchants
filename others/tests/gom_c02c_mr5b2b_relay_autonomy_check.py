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
    empty=rear['empty_path']
    assert len(set(empty))==len(empty) and empty[-1]==p['hub']
    for i,(a,b) in enumerate(zip(empty,empty[1:])):
        price_edge(rear['empty_edges'][i],a,b,0,h['areas'][rear['actor']])
    assert rear['empty_days']==sum(r['days'] for r in rear['empty_edges'])
    eq(rear['empty_estimate'],sum(r['total'] for r in rear['empty_edges']))
    for i,j in enumerate(p['jobs']):
        edges=p['edges'][j['start']:j['end']]
        assert j['days']==sum(r['days'] for r in edges)
        eq(j['estimate'],sum(r['total'] for r in edges))
        eq(p['price'][['first','second'][i]],3+.25*units*j['days'])
    assert rear['empty_days']<=p['jobs'][0]['days']+5
    assert p['estimated']==p['day']+max(p['jobs'][0]['days'],rear['empty_days'])+rear['days']
    eq(p['price']['goods'],p['ask']*p['quantity'])
    eq(p['price']['storage'],units*float(hubs[p['hub']]['rate'])*5)
    costs=sum(p['price'][k] for k in ('first','second','storage'))
    eq(p['price']['costs'],costs)
    assert p['price']['goods']<=p['bid']*p['quantity']+1e-9
    if p['request']['origin']=='buy':
        assert p['payer']==p['cost_payer'] and p['price']['goods']+costs<=p['bid']*p['quantity']+1e-9
    else:
        assert p['cost_payer']==['city_private',p['src'],''] and p['price']['goods']>costs
    obs=p['observation']
    assert obs['received']<=p['day'] and 0<=p['day']-obs['observed']<14
    assert (obs['buy_id'],obs['sell_id'])==(p['buy_id'],p['sell_id'])
    assert p['quantity']<=obs['request']['quantity']


def audit(file):
    h,*rows,footer=map(json.loads,file.open())
    assert footer['complete'] and footer['day']==rows[-1]['day'] and footer['rng']==197902706
    money=accounts(h['initial'])
    goods=physical(h['initial'])
    prev=h['initial']
    counts=Counter()
    timings=[]
    ledgers={}
    for row in rows:
        assert row['day'] in (prev['day'],prev['day']+1)
        other_activity(row,money)
        for items in row['flows'].values():
            for product,f in items.items():
                goods[product]+=sum(f[k] for k in CREATED)-sum(f[k] for k in CONSUMED)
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
            if event=='accept':
                terms(p,h)
                for k in ('goods','first','second','storage'):
                    eq(pockets[k],p['price'][k])
            if event in ('accept','depart','pickup'):
                actor=p['jobs'][0 if e['index']<p['jobs'][0]['end'] else 1]['actor']
                fare=p['edges'][e['index']]
                eq(sum(n for a,b,n,k in e['legs'] if a[:2]==['npc',actor] and k.startswith('mr4_')),fare['total'])
            if event=='empty_depart' or (event=='accept' and p['jobs'][1]['empty_edges']):
                j=p['jobs'][1]
                fare=j['empty_edges'][e['rear_index']]
                eq(sum(n for a,b,n,k in e['legs'] if a[:2]==['npc',j['actor']] and k.startswith('relay_reposition')),fare['total'])
            if event=='deposit':
                eq(pockets['first'],0)
                assert e['holder']==p['warehouse_id'] and e['slot']=='occupied'
            if event=='deliver':
                assert e['holder']=='' and e['slot']=='released'
                eq(sum(pockets.values()),0)
            counts[event]+=1
        seen=set()
        caps=Counter()
        fleet={a['id']:a for a in row['fleet']}
        for k,p in row['contracts'].items():
            for pocket,n in p['cash'].items():
                eq(ledgers[k][pocket],n)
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
                if p['leg']==0 and i==1:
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
            if p['state']=='stored':
                assert p['holder']==p['warehouse_id']
            else:
                assert p['holder']==p['jobs'][p['leg']]['actor']
        for hub,cap in caps.items():
            assert cap<=int(hubs[hub]['capacity'])
        actual=physical(row)
        for key in actual.keys()|goods.keys():
            eq(actual[key],goods[key])
        for key,value in accounts(row).items():
            eq(value,money[key])
        timings.append(row['us'])
        prev=row
    print(file.name,'OK',footer,'events',dict(counts),'median/max us',median(timings),max(timings))
    return h,rows,footer


if __name__=='__main__':
    for f in sys.argv[1:]:
        h,rows,footer=audit(Path(f))
        for k,p in rows[-1]['contracts'].items():
            print(k,p['pid'],p['quantity'],p['request']['path'],p['jobs'][1]['empty_path'],
                  p['day'],p['estimated'],p.get('delivered'),p['state'],
                  [round(p['price'][key]-j['spent']-j.get('empty_spent',0),3) for key,j in zip(['first','second'],p['jobs'])])
