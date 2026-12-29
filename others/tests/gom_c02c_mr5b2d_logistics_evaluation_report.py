"""Usage: python3 -B ..._report.py INPUT_DIR B|C OUTPUT_PREFIX [short]"""
import csv,hashlib,math,sys,json,time,itertools
from collections import Counter,defaultdict
from statistics import median
from pathlib import Path
from gom_c02c_mr5b2d_logistics_evaluation_check import (
    days,clean,windows,inputs,household,ratio,opportunity,combined,convert,overlap,waiting,settled,audit,eq,accounts)

start=time.monotonic()
root,mode,out=Path(sys.argv[1]),sys.argv[2],sys.argv[3]
short='short' in sys.argv
src=root/('short91.jsonl' if short else mode+'91.jsonl')
h,rows,f=audit(src)
init=h['initial']
days(rows,8 if short else 60)
assert init['day']==119 and h['profit']=={'B':'guard_v1','C':'floor_v1'}[mode]
assert h['seed']==40401 and h['auto'] and float(h['scale'])==.025
assert f==dict(day=rows[-1]['day'],complete=True,rng=197902706)
assert len(init['fleet'])==9 and all(a['cash']==200 for a in init['fleet'])
ids=list(h['areas'])
assert len(ids)==6
def check_ref():
    # PR89 used the live bid field; R1 stores the lower public ceiling.
    with (root/('p'+mode+'.jsonl')).open() as fin:
        base=json.loads(next(fin))
        assert all(h[k]==base[k] for k in ('master','geo','initial','settings','areas'))
        for r,line in zip(rows[:21],fin):
            a,b=clean(r),clean(json.loads(line))
            for k,p in b['contracts'].items():
                p['bid']=min(p['bid'],p['observation']['bid'])
            assert a==b,(r['day'],[k for k in a if a[k]!=b[k]])
check_ref()
city={r['city_id']:r['province'] for r in csv.DictReader(open('data/cities.csv',encoding='utf-8-sig'))}
assert len(city)==24
groups={i:[i] for i in ids}
for i in ids:groups.setdefault(city[h['homes'][i]],[]).append(i)
groups['ALL']=ids
state={r['day']:r for r in [init]+rows}
fleet={d:{a['id']:a for a in r['fleet']} for d,r in state.items()}
tables=defaultdict(list)
def add(name,**kw):tables[name].append(dict(mode=mode,**kw))
def mean(a):return ratio(sum(a),len(a))
def gap(ds,lo,hi):
    a=[lo-1]+sorted(set(ds))+[hi+1]
    return max(y-x-1 for x,y in zip(a,a[1:]))
def fares(c,fare,kind):
    c[kind]+=fare['total']
    for k in ('travel','tax','toll'):c[k]+=fare[k]

daily=defaultdict(Counter)
trips=[]
parents=rows[-1]['contracts']
deliveries=[]
visits=set()
booking=defaultdict(list)
opps=defaultdict(list)
diag=defaultdict(Counter)
for r in rows:
    d=r['day']
    assert (r['player']['cash'],r['player']['cap'],r['player']['city'])==(500,40,'RE0001')
    prior=state[d-1]
    decisions={e['actor']:e for e in r['decisions'] if e['actor'] in ids}
    assert len(decisions)==6
    for e in r['npc']:
        if 'trip' not in e:continue
        t=e['trip']
        i=t['actor']
        trips.append(t)
        c=daily[d,i]
        if t['jobs']:
            booking[i].append(d)
            c['direct']+=1
        else:c['empty']+=1
        fares(c,t['fare'],'direct_cost' if t['jobs'] else 'sales_cost')
    for e in r['arrivals']:
        t=e['trip']
        visits.add((d,t['dest'],t['actor']))
        for j in t['jobs']:
            deliveries.append((d,'direct',j))
            daily[d,t['actor']]['direct_pay']+=j['reward']
    for j in r['received']['jobs']:deliveries.append((d,'bg',j))
    for e in r['events'][len(prior['events']):]:
        p=r['contracts'][str(e['id'])]
        a,b=p['jobs']
        kind=e['event']
        if kind=='accept':
            for j in (a,b):
                booking[j['actor']].append(d)
                daily[d,j['actor']]['assign']+=1
        if kind in ('accept','depart','pickup'):
            i=a['actor'] if e['index']<a['end'] else b['actor']
            fares(daily[d,i],p['edges'][e['index']],'relay_cost')
        if kind=='empty_depart' or (kind=='accept' and b['empty_edges']):
            fares(daily[d,b['actor']],b['empty_edges'][e['rear_index']],'reposition_cost')
        if kind=='deliver':deliveries.append((d,'relay',p))
        for x,y,n,k in e['legs']:
            if k=='relay_reward':daily[d,y[1]]['relay_pay']+=n
    for i in ids:
        a=fleet[d][i]
        if a['last_arrival_day']==d:visits.add((d,a['city'],i))
        c=daily[d,i]
        e=decisions[i]
        c['wait']=int(e['reason']=='wait')
        c['cash_reject']=e.get('plan',{}).get('excluded',{}).get('cash',0)
        c['delta']=c['direct_pay']+c['relay_pay']-c['travel']-c['tax']-c['toll']
        eq(c['delta'],a['cash']-fleet[d-1][i]['cash'])
    balances=accounts(r)
    assert len(balances)==58 and min(balances.values())>=-1e-7
    holds=sum(sum(p['cash'].values()) for p in r['contracts'].values())
    holds+=sum(j['goods'] for j in r["bg"].values())
    holds+=sum(j['goods']+j['reward'] for t in trips if t['eta']>d for j in t['jobs'])
    eq(sum(balances.values())+holds,94700)
    public=r['detail']['public']
    for dest,(note,tax,fares_list) in public['remote'].items():
        picks=opportunity(d,r['player']['cash'],public['local'],note,tax,fares_list)
        if picks is None:
            diag[d]['unknown']+=1
            continue
        diag[d]['reports']+=1
        for pid,x in picks.items():
            if not x:diag[d]['budget_or_limit']+=1
            elif x[0]<=0:diag[d]['raw_only' if x[5]>x[4] else 'no_spread']+=1
            else:
                net,q,t,fare,ask,bid,key=x
                opps[d].append(net)
                add('offers',day=d,dest=dest,pid=pid,qty=q,ask=ask,bid=bid,tax=tax,fare=fare,net=net,
                    days=t,daily=net/t,observed=note['observed_day'],received=note['received_day'],order=key)
    idle=[]
    for i,e in decisions.items():
        a=fleet[d][i]
        unbound=not a['enroute'] and not any(j['actor']==i and not j['done'] for p in r['contracts'].values() for j in p['jobs'])
        if 'relay' in e:
            diag[d]['search']+=1
            diag[d]['proxy']+=len(idle)
            diag[d]['candidate_pairs']+=len(idle)*int(e['relay']['candidates']>0)
        if waiting(e['reason'],unbound):
            idle.append(i)
    diag[d]['idle_pairs']=sum(fleet[d][i]['city']==fleet[d][j]['city'] for i,j in itertools.combinations(idle,2))
    add('daily',day=d,cash=sum(fleet[d][i]['cash'] for i in ids),escrow=holds,parents=len(r['contracts']),
        active=sum(p['state']!='delivered' for p in r['contracts'].values()),stored=sum(p['slot']=='occupied' for p in r['contracts'].values()),
        idle=' '.join(i+'@'+fleet[d][i]['city'] for i in idle),known=diag[d]['reports'],unknown=diag[d]['unknown'],
        positive=len(opps[d]),best=max(opps[d],default=None),proxy=diag[d]['proxy'],idle_pairs=diag[d]['idle_pairs'],
        advance_ms=r['detail']['elapsed']/1000,observed_ms=r['us']/1000)

for i in ids:
    add('areas',actor=i,home=h['homes'][i],province=city[h['homes'][i]],area=' '.join(h['areas'][i]),
        shared=' '.join(j+'='+str(len(set(h['areas'][i])&set(h['areas'][j]))) for j in ids if j!=i))
empty=[t for t in trips if not t['jobs']]
loaded=[t for t in trips if t['jobs']]
end=rows[-1]['day']
for t in trips:
    i=t['actor']
    d=t['departure_day']
    a=t['eta']
    nxt=min([x['departure_day'] for x in empty if x['actor']==i and x['departure_day']>d],default=end+1)
    reason=next(e['reason'] for e in state[d]['decisions'] if e['actor']==i)
    add('trips',actor=i,day=d,src=t['src'],dest=t['dest'],eta=a,reason=reason,jobs=len(t['jobs']),load=t['load_used'],
        cost=t['fare']['total'],reward=sum(j['reward'] for j in t['jobs']),net=settled(t,end) if t['jobs'] else None,
        conversion=convert(a,booking[i],nxt,end) if not t['jobs'] else None,
        overlap=' '.join(x['actor'] for x in empty if x!=t and overlap(x,t)) if not t['jobs'] else '',
        colocated=' '.join(j for j in ids if j!=i and not fleet[a][j]['enroute'] and fleet[a][j]['city']==t['dest']) if a<=end else None)
for d,k,j in deliveries:
    add('supply',day=d,kind=k,src=j['src'],dest=j['dest'],province=city[j['dest']],purpose=j['purpose'],pid=j['pid'],
        qty=j['quantity'],goods=j.get('goods',j.get('price',{}).get('goods')),job=j['job_id'])
for t in loaded:
    for j in t['jobs']:
        add('fees',kind='direct',day=t['departure_day'],job=j['job_id'],origin=j['origin'],payer=j['reward_payer'][1],
            goods=j['goods'],fee=j['reward'],storage=0,refund=0,arrears=0,paid=j['reward'] if t['eta']<=end else 0,
            margin=j['goods']-j['reward'] if j['origin']=='sell' else j['bid']*j['quantity']-j['goods']-j['reward'])
for p in parents.values():
    z=p['price']
    origin=p['request']['origin']
    add('fees',kind='relay',day=p['day'],job=p['job_id'],origin=origin,payer=p['cost_payer'][1],goods=z['goods'],
        fee=z['costs'],storage=p['prepaid_used']+p['extra_paid'],refund=p['refund'],arrears=sum(x['due'] for x in p['arrears']),
        paid=sum(z[k] for k,j in zip(('first','second'),p['jobs']) if j['done']),
        margin=z['goods']-z['costs'] if origin=='sell' else p['observation']['bid']*p['quantity']-z['goods']-z['costs'])
    for i,j in enumerate(p['jobs']):
        paid=p.get('delivered' if i else 'deposited')
        reward=z[['first','second'][i]]
        spent=j['spent']+j.get('empty_spent',0)
        add('legs',job=p['job_id'],day=p['day'],actor=j['actor'],leg=i+1,hub=p['hub'],eta=p['eta'],release=paid,
            days=(paid or end)-p['day'],reward=reward,spent=spent,net=reward-spent if paid else None,
            planned=j['estimate']+j.get('empty_estimate',0),empty_days=j.get('empty_days',0),empty_cost=j.get('empty_spent',0),
            early=max(0,(p.get('deposited') or end)-(j.get('hub_eta') or end)) if i else 0)

def ledger(lo,hi):
    def selected(d):return d and lo<=d<=hi
    dates=range(lo,hi+1)
    result={}
    for label,group in groups.items():
        cash=combined([[fleet[d][i]['cash'] for d in range(lo-1,hi+1)] for i in group])
        sums=Counter()
        for d in dates:
            cell=Counter()
            for i in group:cell.update(daily[d,i])
            sums.update(cell)
            eq(cell['delta'],cash[d-lo+1]-cash[d-lo])
            if hi-lo==59 or short:
                add('cash',day=d,unit=label,cash=cash[d-lo+1],direct=cell['direct_pay'],relay=cell['relay_pay'],
                    loaded=cell['direct_cost'],sales=cell['sales_cost'],relay_cost=cell['relay_cost'],empty=cell['reposition_cost'],
                    tax=cell['tax'],toll=cell['toll'],delta=cell['delta'])
        eq(cash[-1]-cash[0],sums['delta'])
        complete=[t for t in loaded if t['actor'] in group and selected(t['eta'])]
        work=[j for j in tables['legs'] if j['actor'] in group and selected(j['release'])]
        busy=sum(t['fare']['days'] for t in complete)+sum(j['days'] for j in work)
        nets=[settled(t,hi) for t in complete]+[j['net'] for j in work]
        active=[t for t in loaded if t['actor'] in group and t['departure_day']<=hi<t['eta']]
        pending=[j for p in state[hi]['contracts'].values() for j in p['jobs'] if j['actor'] in group and not j['done']]
        due=sum(j['reward'] for t in active for j in t['jobs'])+sum(j['reward'] for j in tables['legs'] if j['actor'] in group and j['day']<=hi<(j['release'] or hi+1))
        sunk=sum(t['fare']['total'] for t in active)+sum(j['spent']+j.get('empty_spent',0) for j in pending)
        if lo==120:eq(sum(nets)-sums['sales_cost']-sunk,sums['delta'])
        dep=[t for t in empty if t['actor'] in group and selected(t['departure_day'])]
        turns=[]
        for t in dep:
            i=t['actor']
            nxt=min([x['departure_day'] for x in empty if x['actor']==i and x['departure_day']>t['departure_day']],default=end+1)
            turns.append(convert(t['eta'],booking[i],nxt,hi))
        result[label]=dict(begin=cash[0],close=cash[-1],minimum=min(cash),delta=sums['delta'],direct_pay=sums['direct_pay'],
            relay_pay=sums['relay_pay'],travel=sums['travel'],tax=sums['tax'],toll=sums['toll'],sales_cost=sums['sales_cost'],
            reposition=sums['reposition_cost'],empty=len(dep),converted=sum(isinstance(x,int) for x in turns),
            moving=turns.count('moving'),censored=turns.count('censored'),wait=sums['wait'],cash_reject=sums['cash_reject'],
            no_booking_gap=gap([d for i in group for d in booking[i] if selected(d)],lo,hi),
            direct=len(complete),legs=len(work),net=sum(nets),low=min(nets,default=None),median=median(nets) if nets else None,
            losses=sum(n<0 for n in nets),busy=busy,daily=ratio(sum(nets),busy),wip=len(active)+len(pending),due=due,sunk=sunk)
        add('ledger',lo=lo,hi=hi,unit=label,n=len(group),**result[label])
    for k in ('begin','close','delta','direct_pay','relay_pay','travel','tax','toll','net','due','sunk','busy'):
        for names in [ids,set(city.values())]:eq(sum(result[i][k] for i in names),result['ALL'][k])
    return result['ALL']

def totals(lo,hi):
    def within(d):return d and lo<=d<=hi
    period=[state[i] for i in range(lo,hi+1)]
    last=state[hi]
    jobs=[t for t in loaded if within(t['eta'])]
    rel=[p for p in parents.values() if within(p.get('delivered'))]
    bg=[j for d,k,j in deliveries if k=='bg' and within(d)]
    counts=Counter()
    for r in period:counts.update(diag[r['day']])
    moves=[t for t in empty if within(t['departure_day'])]
    pairs=[(a,b) for a,b in itertools.combinations(moves,2) if overlap(a,b)]
    nets=[x for r in period for x in opps[r['day']]]
    times=sorted(r['detail']['elapsed']/1000 for r in period)
    searches=[e['relay'] for r in period for e in r['decisions'] if 'relay' in e]
    a=ledger(lo,hi)
    add('comparison',lo=lo,hi=hi,**a,started=sum(within(t['departure_day']) for t in loaded),
        mixed=sum(len(t['jobs'])>1 for t in jobs),jobs=sum(len(t['jobs']) for t in jobs),
        qty=sum(j['quantity'] for t in jobs for j in t['jobs']),capacity_days=sum(t['load_used']*t['fare']['days'] for t in jobs),
        fill=ratio(sum(t['load_used'] for t in jobs),sum(fleet[hi][t['actor']]['cap'] for t in jobs)),
        relay_start=sum(within(p['day']) for p in parents.values()),relay_done=len(rel),relay_qty=sum(p['quantity'] for p in rel),
        relay_capacity_days=sum(p['load']*sum(j['days'] for j in p['jobs']) for p in rel),
        parent_net=sum(sum(p['price'][k] for k in ('first','second'))-sum(j['spent']+j.get('empty_spent',0) for j in p['jobs']) for p in rel),
        bg=len(bg),bg_qty=sum(j['quantity'] for j in bg),blank=24-len(set(j['dest'] for d,k,j in deliveries if within(d))),
        escrow=94700-sum(accounts(last).values()),overlap=len(pairs),same_day=sum(x['departure_day']==y['departure_day'] for x,y in pairs),
        idle_pairs=counts['idle_pairs'],searches=len(searches),proxy=counts['proxy'],candidate_pairs=counts['candidate_pairs'],
        known=counts['reports'],unknown=counts['unknown'],limit=counts['budget_or_limit'],no_spread=counts['no_spread'],raw_only=counts['raw_only'],
        positive=len(nets),op_days=sum(bool(opps[r['day']]) for r in period),best=max(nets,default=None),typical=median(nets) if nets else None,
        p50=median(times),p95=times[math.ceil(.95*len(times))-1],max_ms=max(times),observed_p50=median(r['us']/1000 for r in period),
        search_ms=sum(e['usec_search'] for e in searches)/1000,quote_ms=sum(e['usec_quote'] for e in searches)/1000,
        scans=sum(e['scans'] for e in last['events'] if within(e['day'])),projection_days=sum(sum(r['projection'].values()) for r in period),
        history=len(last['contracts']),active=sum(p['state']!='delivered' for p in last['contracts'].values()))

def demand(lo,hi):
    period=[state[i] for i in range(lo,hi+1)]
    last=period[-1]
    totals_row=tables['comparison'][-1]
    classes=defaultdict(Counter)
    works=defaultdict(Counter)
    runs=Counter()
    output=defaultdict(Counter)
    for r in period:
        detail=r['detail']
        for address,tiers in detail['classes'].items():
            for tier,y in tiers.items():
                c=y['current']
                z=y['deferred']
                _,lost=household(y)
                x=classes[address,tier]
                for k in ('wanted','normal','substituted','unmet'):x[k]+=c[k]
                for k in ('accrued','repaid','lost_current'):x[k]+=z[k]
                x['expired']+=lost
                x['closing']=z['closing']
                x['short']+=int(c['unmet']>1e-9)
                runs[address,tier]=runs[address,tier]+1 if c['unmet']>1e-9 else 0
                x['streak']=max(x['streak'],runs[address,tier])
        ind=detail['industry']
        def collect(kind,key,pid,item):
            inputs(item)
            x=works[kind,key,pid]
            for k in ('desired','used','unmet','expired'):x[k]+=item.get(k,0)
            x['short']+=int(item['unmet']>1e-9)
        for kind in ('maintenance','supplements'):
            for k,item in ind[kind].items():
                c,site,pid,_=k.split(':')
                collect(kind,c+':'+site,pid,item)
        for key,item in ind['recipes'].items():
            for pid,v in item['inputs'].items():collect('input',key,pid,v)
            x=output['recipe',key,item['product_id']]
            x.update({k:item[k] for k in ('desired','output','nominal','equipment')})
            x['active']+=item['output']>0
        for key,item in ind['base'].items():
            for pid,n in item['outputs'].items():
                x=output['base',key,pid]
                x['nominal']+=item['nominal_outputs'][pid]
                x['output']+=n
                x['active']+=n>0
                x['equipment']+=item['equipment']
    aggregates=defaultdict(Counter)
    for (address,tier),x in classes.items():
        c,g=address.split(':')
        aggregates[g].update(x)
        if hi-lo!=20:
            add('house',lo=lo,hi=hi,city=c,dg=g,tier=tier,**x,fill=ratio(x['normal']+x['substituted'],x['wanted']))
    for g,x in aggregates.items():
        del x['streak']
        add('needs',lo=lo,hi=hi,dg=g,**x,fill=ratio(x['normal']+x['substituted'],x['wanted']))
    for (kind,key,pid),x in works.items():
        if hi-lo!=20:add('industry',lo=lo,hi=hi,kind=kind,site=key,pid=pid,**x,fill=ratio(x['used'],x['desired']))
    for (kind,key,pid),x in output.items():
        if hi-lo!=20:add('output',lo=lo,hi=hi,kind=kind,site=key,pid=pid,nominal=x['nominal'],
            desired=x.get('desired'),actual=x['output'],active=x['active'],equipment=x['equipment']/len(period))
    totals_row.update(house_short=sum(x['short'] for x in classes.values()),
        house_classes=len(classes)*len(period),input_short=sum(x['short'] for (k,_,_),x in works.items() if k=='input'),
        recipes_active=sum(x['active'] for (k,_,_),x in output.items() if k=='recipe'),
        recipes_total=sum(len(r['detail']['industry']['recipes']) for r in period))

    for c in city:
        dest=[(d,k,j) for d,k,j in deliveries if lo<=d<=hi and j['dest']==c]
        stops=[d for d,s,i in visits if lo<=d<=hi and s==c]
        purchases=[(k,v) for k,v in last['book'].items() if k.startswith(c+'/') and k.endswith('/buy')]
        offers=[v for k,v in last['book'].items() if k.startswith(c+'/') and k.endswith('/sell')]
        shipped=[d for d,k,j in dest]
        add('cities',lo=lo,hi=hi,city=c,region=city[c],visits=len(stops),last_visit=max(stops,default=None),
            visit_gap=gap(stops,lo,hi),last_delivery=max(shipped,default=None),delivery_gap=gap(shipped,lo,hi),
            jobs=len(dest),direct=sum(j['quantity'] for d,k,j in dest if k=='direct'),
            relay=sum(j['quantity'] for d,k,j in dest if k=='relay'),bg=sum(j['quantity'] for d,k,j in dest if k=='bg'),
            buys=len(purchases),open_qty=sum(v[1] for k,v in purchases),old=sum(hi-v[3]>=14 for k,v in purchases),
            age=max([hi-v[3] for k,v in purchases],default=None),sell_qty=sum(v[1] for v in offers),
            reserved=sum(j['remaining'] for j in last['receipts'].values() if j['city']==c),
            hh_short=sum(x['short'] for (k,_),x in classes.items() if k.startswith(c+':')),
            input_short=sum(x['short'] for (t,k,_),x in works.items() if t=='input' and k.startswith(c+':')))
    balances=[accounts(state[d]) for d in range(lo-1,hi+1)]
    for k,v in balances[0].items():
        add('accounts',lo=lo,hi=hi,kind=k[0],owner=k[1],begin=v,minimum=min(x[k] for x in balances),close=balances[-1][k])
    if hi-lo!=20:
        for key,(oid,qty,price,issued) in last['book'].items():
            c,use,pid,side=key.split('/')
            quotes=[r['book'][key][2] for r in period if key in r['book']]
            add('orders',day=hi,city=c,purpose=use,pid=pid,side=side,qty=qty,age=hi-issued,
                first=quotes[0],close=price,low=min(quotes),high=max(quotes),listed=len(quotes))
for lo,hi in ([(120,127)] if short else windows):
    totals(lo,hi)
    demand(lo,hi)
for name,items in tables.items():
    with open(out+'_'+name+'.csv','w',newline='') as stream:
        writer=csv.DictWriter(stream,fieldnames=list(items[0]),lineterminator='\n')
        writer.writeheader()
        for row in items:writer.writerow({k:round(v,8) if isinstance(v,float) else v for k,v in row.items()})
print(mode,src.stat().st_size,hashlib.file_digest(src.open('rb'),'sha256').hexdigest(),round(time.monotonic()-start,3))
