"""No simulation, no writes to the inputs. Usage: report.py B91.jsonl PREFIX"""
from gom_c02c_mr5b2e1a1_order_dispatch_audit import *
from gom_c02c_mr5b2e1_staple_diagnosis_supply import save
from gom_c02c_mr5b2e1_staple_diagnosis_carrier import terms,sizes
from gom_c02c_mr5b2e1_staple_diagnosis_supply import master,edges as roads
ranks={r["city_id"]:int(r["rank_candidate"]) for r in master("economy_v1/cities")}
from itertools import product

def streak(previous,wanted,n):
    return previous+1 if wanted>0 and n>1e-9 else 0

def remaining(need,quantities):
    return max(0,need-sum(K[p]*n for p,n in quantities.items()))

def room(pool,off,stop):
    return sum(max(0,q-x) for date,stage,q,x in pool if off<=date<=stop)

def key(c,p):
    return c+'/household/'+p+'/buy'

def simulate(lines,need,capacity,buyer,seller,cash,fares,src,dest,expand=False,single=None):
    # One commodity per line, recompute fees on the combined quantity.
    unique_lines={}
    for line in lines:
        if line[2] is not None and (not single or single==line[0]):
            unique_lines.setdefault(line[0],line)
    items=list(unique_lines.values())
    def quote(quantities):
        b,s=buyer,seller
        reward=units=amount=0
        chosen=[]
        for (p,ask,bid,_,_),q in zip(items,quantities):
            if q==0:
                continue
            n,fee,who=terms(q,sizes[p],fares[0]['days'],ask,bid,b,s,ranks[dest],ranks[src])
            if q!=n:
                return None
            b-=ask*n+fee*(who=='buy')
            s-=fee*(who=='sell')
            units+=n*sizes[p]
            reward+=fee
            amount+=n*K[p]
            chosen.append(p+'x'+str(n))
        if units>capacity or amount>need+1e-9:
            return None
        assert min(b,s)>=-1e-8
        fare=fares[units]['total']
        why='ok' if chosen else 'no_lot'
        if chosen and fare>cash:
            why='fare'
        elif chosen and reward<fare:
            why='loss'
        return amount if why=='ok' else 0,why,reward,fare,' '.join(chosen)
    def panel(minimum,wide):
        limits=[]
        for p,ask,bid,supply,order in items:
            cap=min(supply,capacity//sizes[p],math.floor((need+1e-9)/K[p]))
            limits.append(cap if wide else min(cap,order))
        best=None
        for vector in product(*(range(lo,hi+1) for lo,hi in zip(minimum,limits))):
            result=quote(vector)
            if result is None:
                continue
            rank=(result[0],sum(vector),-result[3],vector)
            if best is None or rank>best[0]:
                best=(rank,vector,result)
        return best[1:]
    regular,old=panel([0]*len(items),False)
    if not expand or old[0]>=need-1e-9:
        return old
    return panel(regular if old[0] else [0]*len(items),True)[1]

def reason(n,qty,raw,small,prior,unrounded):
    if qty>=n:
        return 'drawn'
    if small:
        return 'small'
    if raw>=unrounded-1e-9 and raw>qty:
        return 'floor_gap'
    return 'continued_lower' if prior else 'new_lower'

def report(path):
    base=baseline(path)
    with open(path) as f:
        h,*rows,end=map(json.loads,f)
    fc,cal,orders,access,subs,turns,acts=observe(path)
    history=Counter()
    tables=defaultdict(list)
    agg=defaultdict(Counter)
    causes=defaultdict(Counter)
    substitutions=Counter()
    cohort={}

    for r in rows:
        d=r['day']
        assert len(r['decisions'])==9
        window=120+20*((d-120)//20)
        issued,receipts=orders[d]
        for event in subs[d][0]:
            substitutions[event['source'],event['target']]+=event['fulfillment']
        for c,area in city.items():
            kind,label,p,n=base[d,c]
            if label=='na':
                label=kind
            cohort[d,c]=label
            tier=r['detail']['classes'][c+':DG01']
            wanted=sum(v['current']['wanted'] for v in tier.values())
            history[c]=streak(history[c],wanted,n)
            run=history[c]
            bucket='full' if not run else 'first' if run==1 else '2-3' if run<=3 else '4+'
            horizon=min(cal[d,c,x][1] for x in K)
            def forecast(offset):
                return sum(K[x]*room(cal[d,c,x][2],offset,horizon) for x in K)
            future=forecast(1)

            qty={x:r['book'].get(key(c,x),[0,0])[1] for x in K}
            room_today=remaining(n,qty)
            permitted=sum(access[d][0][c].get(x,0)*K[x] for x in K)
            for a in (c,area,'ALL'):
                for w in (window,0):
                    b=agg[w,a,bucket]
                    b.update(dict(days=1,wanted=wanted,unmet=n,tiny=int(1e-9<n<=.01*wanted),permitted=permitted,
                                  order_low=int(label=='order_low'),future=future))
            if not run:
                continue
            primary=label
            risk='unknown'
            if p:
                k=key(c,p)
                v,physical_row,links,prev=fc[d,c,p]
                lead,stop,log=cal[d,c,p]
                need=math.ceil((n-1e-9)/K[p])
                first=issued.get(k,{})
                assert first['open_qty']==v['qty']>=qty[p]
                assert r['book'][k][0]==first['id']
                start=turns[d*10][7].get(k,[0,0])[1]
                assert start>=qty[p]
                hit=sum(j['remaining'] for j in links if j['purpose']=='household')
                late=sum(j['remaining'] for j in links if j['purpose']=='household' and (j['eta']==None or j['eta']>=d+lead))
                new=sum(j['remaining'] for j in r['receipts'].values() if j['key']==k and str(j['id']) not in receipts)
                if label=='order_low':
                    primary=reason(need,v['qty'],v['raw'],v['small_lot'],prev,n/K[p])
                risk='multi' if room_today<1e-9 else 'insufficient'
                tables['orders'].append((d,c,p,first['id'],first['issued'],need,lead,stop,physical_row.get('free',0),
                    physical_row.get('assigned',{}).get('household',0),v['local'],hit,late,v['arrivals'],v['lead_deficit'],
                    v['deficit'],v['end_owned'],v['raw'],int(v['trigger']),int(v['small_lot']),prev.get('open_qty',0),
                    v['qty'],start,start-qty[p],new,qty[p],risk))
            tables['cases'].append((d,c,label,primary,p,n,wanted,run,permitted,horizon,future,room_today))
            for w in (window,0):
                causes[w,label,primary].update(dict(days=1,unmet=n,alt=int(risk=='multi'),ongoing=int(run>=4)))
        for i,e in enumerate(r['decisions']):
            t=d*10+i
            _,_,actor,src,moving,cash,cap,live,priv,pub=turns[t]
            assert e['actor']==actor
            if actor not in h['areas']:
                continue
            tags=acts[t]
            candidates=0
            for data,plan in tags['direct']:
                lines={l['buy']:l for dst,group in tags['lines'] for l in group}
                cart={l['buy']:(reward,cost,funds) for dst,group,reward,cost,funds in tags['cart'] for l in group}
                official={l['buy']:j for l,j,b in tags['formal']}
                for dst,note in data['neighbors'].items():
                    pairs=[]
                    for food in K:
                        demand_key=key(dst,food)
                        if demand_key not in live:
                            continue
                        seller_key=src+'/free/'+food+'/sell'
                        if seller_key not in live:
                            continue
                        known=note['rows'].get(demand_key)
                        status='visible'
                        if not known:
                            status='missing'
                        elif known['id']!=live[demand_key][0]:
                            status='old_id'
                        tables['reach'].append((d,i,actor,src,dst,food,live[demand_key][0],live[demand_key][1],live[seller_key][1],status))

                    days_to=note['fares'][0]['days']
                    for k,b in note['rows'].items():
                        p=b['pid']
                        if p not in K or b['side']!='buy':
                            continue
                        sell=src+'/free/'+p+'/sell'
                        a=data['local'].get(sell)
                        stage='no_local'
                        if a and a['registered']:
                            stage='terms'
                            if k in lines:
                                stage='capacity' if any(l['buy']==k for l,limit in tags['capacity']) else 'duplicate'
                            if k in cart:
                                reward,cost,funds=cart[k]
                                stage='loss' if reward<cost else 'fare' if cost>funds else 'other_trip'
                            if k in official:
                                stage=official[k].get('error','quoted')
                            if any(j['buy']==k for event in r['npc'] if event['actor']==actor for j in event.get('trip',{}).get('jobs',[])):
                                stage='accepted'
                            candidates+=1
                            current=live.get(k,[None,0])
                            early=turns[d*10][7].get(k,[None,0])[1]-current[1]
                            if stage=='quoted':
                                stage='trip_rejected'
                            tables['pairs'].append((d,i,actor,src,dst,p,b['purpose'],b['id'],note['observed'],note['received'],
                                b['qty'],current[1],early,stage,lines.get(k,{}).get('quantity'),official.get(k,{}).get('quantity')))
                            if b['purpose']=='household' and current[0]==b['id'] and sell in live and a['id']==live[sell][0]:
                                live_bid=r['morning']['book'].get(k)
                                if live_bid and live_bid[0]==b['id']:
                                    pairs.append((p,a['price'],min(b['price'],live_bid[2]),min(live[sell][1],a['qty']),min(b['qty'],current[1])))
                    if not pairs:
                        continue
                    # Earlier firm bookings in this round offset only needs after their usable date.
                    stop=min(cal[d,dst,p][1] for p in K)
                    missing={j:sum(room(cal[d,dst,p][2],j,j)*K[p] for p in K) for j in range(1,stop+1)}
                    earlier_actors={x['actor'] for x in r['decisions'][:i]}
                    earlier_jobs={j['job_id'] for event in r['npc'] if event['actor'] in earlier_actors for j in event.get('trip',{}).get('jobs',[])}
                    for job in r['receipts'].values():
                        if job['city']!=dst:
                            continue
                        if job['purpose']!='household' or job['pid'] not in K or str(job['id']) in receipts or job['eta']==None:
                            continue
                        if job['id'] not in earlier_jobs:
                            continue
                        remain=job['remaining']*K[job['pid']]
                        for j in range(job['eta']-d+1,stop+1):
                            use=min(missing[j],remain)
                            missing[j]-=use
                            remain-=use
                    need=sum(x for j,x in missing.items() if j>days_to)
                    pairs.sort(key=lambda line:(line[2]/K[line[0]],line[0]))
                    args=(pairs,need,cap,priv[dst],priv[src],cash,note['fares'],src,dst)
                    old=simulate(*args)
                    relaxed=simulate(*args,expand=True)
                    one=simulate(*args,single=pairs[0][0])
                    assert relaxed[0]+1e-9>=old[0]
                    tables['static'].append((d,i,actor,src,dst,cohort[d,dst],stop,days_to,need,one[0],*old,*relaxed))
            for pos,(l,j,budget) in enumerate(tags['formal']):
                if l['pid'] not in K:
                    continue
                tables['formal'].append((d,i,actor,pos,l['buy'],l['buy_id'],l['bid'],j.get('bid'),l['quantity'],j.get('quantity'),j.get('origin'),j.get('reward'),j.get('error','ok'),budget))
            for trip in [event['trip'] for event in r['npc'] if event['actor']==actor and 'trip' in event]:
                if not trip['jobs']:
                    continue
                dest=trip['dest']
                buyer,seller=priv[dest],priv[src]
                for job in trip['jobs']:
                    funds=pub[dest] if job['purpose']=='public' else buyer
                    n,reward,origin=terms(job['quantity'],job['size'],trip['fare']['days'],job['ask'],job['bid'],funds,seller,ranks[dest],ranks[src])
                    assert (n,origin)==(job['quantity'],job['origin']),(d,i,actor,job,src,dest,funds,seller,ranks[dest],ranks[src],n,origin)
                    eq(reward,job['reward'])
                    if job['purpose']!='public':
                        buyer-=job['goods']+(reward if origin=='buy' else 0)
                    seller-=reward if origin=='sell' else 0
            peers=len(tags['relay'][0][0])-1 if tags['relay'] else None
            paths=Counter('quoted' if a[3] else a[4] for a in tags['path'])
            for k,n in paths.items():
                tables['paths'].append((d,i,actor,k,n))
            tables['turns'].append((d,i,actor,src,int(moving),e['reason'],len(tags['direct']),candidates,
                sum(v[0]=='unknown' for v in e['intel'].values()),peers,len(tags['path']),e.get('relay',{}).get('candidates'),len(tags['formal_relay'])))
    for (w,a,b),v in agg.items():
        if w==0:
            for k,x in v.items():
                eq(x,sum(agg.get((j,a,b),Counter())[k] for j in (120,140,160)))
    assert sum(v['days'] for (w,l,m),v in causes.items() if w==0 and l=='order_low')==104
    assert sum(v['days'] for (w,l,m),v in causes.items() if w==0)==620
    for (w,l,m),v in causes.items():
        if w==0:
            for field,x in v.items():
                eq(x,sum(causes.get((j,l,m),Counter())[field] for j in (120,140,160)))
    for d,c,label,primary,p,n,wanted,run,permitted,horizon,future,left in tables['cases']:
        if not p:
            continue
        edges=[a for a in tables['reach'] if a[0]==d and a[4]==c and a[5]==p]
        seen=[a for a in tables['pairs'] if a[0]==d and a[4]==c and a[5]==p and a[6]=='household']
        issued=orders[d][0]
        sellers=[src for src in city if src!=c and src+'/free/'+p+'/sell' in issued]
        linked=[src for src in sellers if frozenset((src,c)) in roads]
        stage='no_export' if not sellers else 'no_road' if not linked else 'no_search'
        if edges:
            stage='not_seen'
        if seen:
            stage='seen'
        if any(j[13]=='accepted' for j in seen):
            stage='accepted'
        tables['dispatch'].append((d,c,label,p,len(sellers),len(linked),len(edges),len(seen),stage))
    assert len(tables['cases'])==620 and len(tables['turns'])==360
    save('groups','start area streak days wanted unmet ratio tiny permitted low future',
         [(*k,v['days'],v['wanted'],v['unmet'],v['unmet']/v['wanted'],v['tiny'],v['permitted'],v['order_low'],v['future']) for k,v in sorted(agg.items())])
    save('causes','start cohort main days unmet multi ongoing',[(*k,v['days'],v['unmet'],v['alt'],v['ongoing']) for k,v in sorted(causes.items())])
    save('sub','source target amount',[(*k,x) for k,x in sorted(substitutions.items())])
    headers={'dispatch':'day city cohort pid sellers linked live seen stage',
             'reach':'day turn actor src dst pid id demand supply status',
             'formal':'day turn actor position key id observed_bid effective_bid requested qty payer reward result budget_after',
             'orders':'day city pid id issued need lead end free assigned local firm late used lead_gap deficit owned raw trigger small prior qty before reduction booked close other',
             'cases':'day city cohort main pid unmet wanted streak permitted horizon projected open_gap',
             'turns':'day turn actor src moving decision search matches unknown partners paths relay_candidates attempts',
             'pairs':'day turn actor src dst pid purpose observed_id observed received known live earlier stage estimate quote',
             'static':'day turn actor src dst cohort horizon travel need single current reason reward fare items relaxed reason2 reward2 fare2 items2',
             'paths':'day turn actor result count'}
    for name,header in headers.items():
        save(name,header,tables[name])
if __name__=='__main__':
    report(sys.argv[1])
