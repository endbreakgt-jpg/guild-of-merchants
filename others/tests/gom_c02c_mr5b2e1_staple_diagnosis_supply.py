"""Run from repo root with B91.jsonl and output prefix as arguments."""
import csv, json, sys, math
from pathlib import Path
from collections import Counter, defaultdict
from gom_c02c_mr5b2a_relay_foundation_check import eq, physical, roads
from gom_c02c_mr5b2d_logistics_evaluation_check import days, household, ratio, inputs

def master(name):
    return list(csv.DictReader(open('data/'+name+'.csv',encoding='utf-8-sig')))

def save(name,header,rows):
    with open(sys.argv[2]+'_'+name+'.csv','w',newline='') as f:
        w=csv.writer(f,lineterminator='\n')
        w.writerow(header.split())
        for row in rows:
            assert len(row)==len(header.split())
            w.writerow([round(x,8) if isinstance(x,float) else x for x in row])

def load():
    with open(sys.argv[1]) as f:
        h,*rows,last=map(json.loads,f)
    days(rows,60)
    assert last==dict(day=179,complete=True,rng=197902706)
    assert h['profit']=='guard_v1' and h['seed']==40401 and h['initial']['day']==119
    return h,rows

K={r['product_id']:float(r['fulfillment_per_unit']) for r in master('economy_v1/household/demand_products') if r['group_id']=='DG01'}
city={r['city_id']:r['province'] for r in master('cities')}
edges={frozenset([x['from'],x['to']]) for x in roads}
windows=[(120,139),(140,159),(160,179),(120,179)]

def span(ds):
    best=run=0
    last=-1
    for d in sorted(set(ds)):
        run=run+1 if d==last+1 else 1
        last=d
        best=max(best,run)
    return min(ds,default=None),len(set(ds)),best

def trace(p,graph,path=()):
    if p in path:
        yield '>'.join(path+(p,'cycle'))
    elif not graph.get(p):
        yield '>'.join(path+(p,))
    else:
        for q in sorted(graph[p]):
            yield from trace(q,graph,path+(p,))

def holdings(r,p):
    town=sum(s.get(p,[0])[-1] for s in r['stock'].values())
    merchant=sum(a['cargo'].get(p,0) for a in r['fleet']+[r['player']])
    depot=sum(j['quantity'] for j in r['contracts'].values() if j['state']=='stored' and j['pid']==p)
    transit=physical(r)[p]-town-merchant-depot
    return town,merchant,depot,transit

def gap(r,c):
    return sum(t['current']['unmet'] for t in r['detail']['classes'][c+':DG01'].values())

def balance(lo,hi,p,k,v,start,end):
    produced=v['base_output']+v['processing_output']
    used=v['processing_input']
    other=sum(v[x+'_used'] for x in ('maintenance','supplement','public','business'))
    eat=sum(v[x+'_used'] for x in ('current_normal','current_substitute','deferred_normal','deferred_substitute'))
    net=produced-used-other
    eq(sum(start)+net+v['correction']-eat,sum(end))
    return (lo,hi,p,k,*start,v['rated'],v['rated_use'],produced,used,other,eat,*end,(v['rated']-v['rated_use'])*k,net*k,(sum(start)-sum(end))*k)

def run():
    h,rows=load()
    state={r['day']:r for r in [h['initial']]+rows}
    graph=defaultdict(set)
    recipe={(a['type_id'],a['recipe_no']):a['output_pid'] for a in master('economy_v1/recipes')}
    for a in master('economy_v1/recipe_inputs'):
        graph[recipe[a['type_id'],a['recipe_no']]].add(a['product_id'])
    sites=defaultdict(set)
    for a in master('economy_v1/grain_outputs'):
        sites[a['product_id']].add(a['city_id']+':'+a['type_id'])
    works=defaultdict(Counter)
    dates=defaultdict(list)
    flows=defaultdict(Counter)
    living=defaultdict(Counter)
    market=defaultdict(Counter)
    stage=Counter()
    moves=[]
    for r in rows:
        d=r['day']
        ind=r['detail']['industry']
        def record(site,p,kind,values,bad):
            key=(site,p,kind)
            works[key].update(values)
            if bad:
                dates[key].append(d)
        for kind in ('maintenance','supplements'):
            for k,v in ind[kind].items():
                c,s,p,_=k.split(':')
                inputs(v)
                record(c+':'+s,p,kind,dict(n=v['nominal_daily'],target=v['desired'],actual=v['used'],missing=v['unmet']),v['unmet']>1e-9)
        for site,v in ind['recipes'].items():
            p=v['product_id']
            sites[p].add(site)
            for raw,u in v['inputs'].items():
                inputs(u)
                record(site,raw,'input',dict(n=u['nominal'],target=u['desired'],actual=u['used'],missing=u['unmet']),u['unmet']>1e-9)
                flows[d,raw]['rated_use']+=u['nominal']
            record(site,p,'recipe',dict(n=v['nominal'],target=v['desired'],actual=v['output'],missing=v['nominal']-v['output']),v['output']<v['nominal']-1e-9)
            flows[d,p]['rated']+=v['nominal']
        for site,v in ind['base'].items():
            for p,x in v['outputs'].items():
                sites[p].add(site)
                n=v['nominal_outputs'][p]
                record(site,p,'base',dict(n=n,target=n*v['equipment'],actual=x,missing=n-x),x<n-1e-9)
                flows[d,p]['rated']+=n
        for k,t in r['detail']['classes'].items():
            c,g=k.split(':')
            for tier,u in t.items():
                household(u)
                v=u['current']
                for area in (c,city[c],'ALL'):
                    for level in (tier,'ALL'):
                        a=living[area,g,level]
                        for fld in ('wanted','normal','substituted','unmet'):
                            a[fld]+=v[fld]
                        a['repaid']+=u['deferred']['repaid']
                        if v['unmet']>1e-9:
                            dates[area,g,level].append(d)
        for e in r['decisions']:
            for prefix,items in [('direct',e.get('plan',{}).get('excluded',{})),('relay',e.get('relay',{}).get('counts',{}))]:
                for reason,n in items.items():
                    stage[prefix,reason]+=n
        for p in K:
            sources={}
            for c in city:
                free,_,protect,qty=r['stock'][c].get(p,(0,{},0,0))
                n=math.floor(free-protect+1e-9)
                ask=r['book'].get(f'{c}/free/{p}/sell')
                if ask and ask[1]:
                    sources[c]=ask
                m=market[c,p]
                m.update(dict(stock=qty,protected=protect,export=n,listed=ask[1] if ask else 0))
                m['locked']+=int(qty>1e-9 and n==0)
                f=r['flows'][c].get(p)
                if f:
                    flows[d,p].update(f)
                for use in ('household','other'):
                    m[use+'_reserved']+=sum(j['remaining'] for j in r['receipts'].values() if j['city']==c and j['pid']==p and (j['purpose']=='household')==(use=='household'))
            for key,(_,n,bid,_) in r['book'].items():
                c,use,item,side=key.split('/')
                if item!=p or side!='buy':
                    continue
                m=market[c,p]
                if use!='household':
                    m['other']+=n
                    continue
                m['household']+=n
                if gap(r,c)<=1e-9:
                    continue
                m['short_bid']+=1
                for source,a in sources.items():
                    if source==c:
                        continue
                    m['pairs']+=1
                    m['near']+=int(city[c]==city[source])
                    if frozenset([c,source]) not in edges:
                        continue
                    m['road']+=1
                    if not any(c in area and source in area and min(area[c],area[source])<3 for area in h['areas'].values()):
                        continue
                    m['area']+=1
                    if a[2]<=bid:
                        m['spread']+=1
                        if r['funds']['private'][c]>=a[2]:
                            m['cash']+=1
        def move(j,kind):
            if j['pid'] in K:
                moves.append((d,kind,j['src'],j['dest'],city[j['src']]!=city[j['dest']],j['pid'],j['purpose'],j['quantity'],j['eta'],j['job_id']))
        for j in r['shipment']['jobs']:
            move(j,'bg')
        for e in r['npc']:
            for j in e.get('trip',{}).get('jobs',[]):
                move(j,'direct')
        for j in r['contracts'].values():
            if j['day']==d:
                move(j,'relay')
    for fld in ('wanted','normal','substituted','unmet','repaid'):
        nationwide=living['ALL','DG01','ALL'][fld]
        eq(nationwide,sum(living[c,'DG01','ALL'][fld] for c in city))
        eq(nationwide,sum(living[c,'DG01','ALL'][fld] for c in set(city.values())))
        eq(nationwide,sum(living['ALL','DG01',t][fld] for t in ('low','mid','high')))
    matched={}
    for r in rows:
        for j in r['received']['jobs']+[j for e in r['arrivals'] for j in e['trip']['jobs']]:
            if j['pid'] in K:
                assert j['job_id'] not in matched
                matched[j['job_id']]=(r['day'],j['src'],j['dest'],j['quantity'])
    assert matched=={job:(eta,src,dst,n) for d,k,src,dst,_,p,u,n,eta,job in moves if eta<=179}
    for lo,hi in windows:
        for p in K:
            between=[(d,n,eta) for d,k,src,dst,cross,item,u,n,eta,job in moves if cross and item==p]
            assert sum(n for d,n,e in between if d<=hi and e>=lo)==sum(n for d,n,e in between if lo<=e<=hi)+sum(n for d,n,e in between if d<=hi<e)
    save('moves','update kind src dest cross pid purpose qty eta job',moves)
    save('stages','scope reason count',[(*k,v) for k,v in sorted(stage.items())])
    cols='stock protected export listed locked household other household_reserved other_reserved short_bid pairs near road area spread cash'
    save('markets','city pid '+cols,[(*k,*(v[x] for x in cols.split())) for k,v in sorted(market.items())])
    save('works','site pid kind nominal target actual missing first days streak',
         [(*k,*(v[x] for x in ('n','target','actual','missing')),*span(dates[k])) for k,v in sorted(works.items())])
    for site,p,kind in works:
        if kind in ('input','maintenance','supplements') and dates[site,p,kind]:
            for item,makers in sites.items():
                if any(m==site or m.startswith(site+':') for m in makers):
                    graph[item].add(p)
    save('chains','pid path suppliers',[(p,t,' '.join(sorted(sites[t.removesuffix('>cycle').split('>')[-1]]))) for p in sorted(K) for t in trace(p,graph)])
    save('living','area group tier wanted normal sub unmet repaid fill first days streak',
         [(*k,*(v[x] for x in ('wanted','normal','substituted','unmet','repaid')),ratio(v['normal']+v['substituted'],v['wanted']),*span(dates[k])) for k,v in sorted(living.items()) if k[1]=='DG01' or k[2]=='ALL' and k[0]=='ALL'])
    totals=[]
    access=defaultdict(Counter)
    for r in rows:
        for c in city:
            missing=gap(r,c)
            f=r['flows'][c]
            left=sum(f.get(p,{}).get('closing',0)*k for p,k in K.items())
            met=sum(t['current']['normal']+t['current']['substituted'] for t in r['detail']['classes'][c+':DG01'].values())
            for a in (c,city[c],'ALL'):
                v=access[a]
                v['full' if missing<=1e-9 else 'partial' if met>1e-9 else 'none']+=1
                if missing>1e-9:
                    v['left']+=left
                    v['positive']+=left>1e-9
                    v['physical_gap']+=max(0,missing-left)
    save('access','area full partial none positive left physical_gap',[(a,*(v[k] for k in ('full','partial','none','positive','left','physical_gap'))) for a,v in sorted(access.items())])
    for lo,hi in windows:
        actual=0
        for p,k in K.items():
            v=Counter()
            for d in range(lo,hi+1):
                v.update(flows[d,p])
            start=holdings(state[lo-1],p)
            end=holdings(state[hi],p)
            row=balance(lo,hi,p,k,v,start,end)
            totals.append(row)
            actual+=row[13]*k
        eq(actual,sum(t['current']['normal']+t['current']['substituted'] for d in range(lo,hi+1) for c in city for t in state[d]['detail']['classes'][c+':DG01'].values()))
    save('balance','lo hi pid k town0 trader0 depot0 road0 rated rated_use produced input other eaten town1 trader1 depot1 road1 rated_eq net_eq draw_eq',totals)

if __name__=='__main__':
    run()
