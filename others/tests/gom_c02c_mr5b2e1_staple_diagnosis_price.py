"""Independent daily snapshots. Never carry a hypothetical balance forward."""
from gom_c02c_mr5b2e1_staple_diagnosis_supply import (
    load, K, city, gap, save, eq, span, Counter, defaultdict, math, windows)
from gom_c02c_mr5b2d_logistics_evaluation_check import opportunity

M=(1.1,1.25,1.5,2,2.5)

def price(v,m):
    return v['reference']*(1+(m-1)*v['urgency'])

def limit(cash,n,bid):
    return min(n,math.floor(cash/bid))

def allocate(cash,orders):
    qty=0
    for n,bid in orders:
        take=limit(cash,n,bid)
        cash-=take*bid
        qty+=take
    assert cash>=-1e-8
    return qty

def status(need,cost,cash):
    if need<=1e-9:
        return 'met'
    if cost is None:
        return 'unknown'
    return 'unit_cash_ok' if cash>=cost else 'unit_cash_short'

def replacement(need,bids,m,wallet,exports):
    options=[]
    for p,(qty,v) in bids.items():
        units=math.ceil(max(0,need-1e-9)/K[p])
        options.append((units*price(v,m),p,units))
    if need<=1e-9 or not options:
        return None,None,status(need,None,wallet),'na'
    cost,p,units=min(options)
    order=bids[p][0]>=units
    supply=exports.get(p,0)>=units
    label={(True,True):'both_ok',(False,True):'order_low',
           (True,False):'export_low',(False,False):'both_low'}[order,supply]
    return cost,p,status(need,cost,wallet),label

def player(rows,state):
    result=defaultdict(Counter)
    for r in rows:
        d=r['day']
        public=r['detail']['public']
        for dest,(note,tax,fares) in public['remote'].items():
            base=opportunity(d,500,public['local'],note,tax,fares)
            for i,m in enumerate(M):
                a=result[i]
                if base is None:
                    a['unknown']+=1
                    continue
                a['known']+=1
                altered=dict(note,rows={})
                for key,b in note['rows'].items():
                    new=b.copy()
                    if b['pid'] in K and '/household/' in key and key.endswith('/buy'):
                        v=state[note['observed_day']]['staple'].get(key)
                        if v is None or abs(v['price']-b['price'])>1e-7:
                            a['unmatched']+=1
                            continue
                        new['price']=b['price'] if i==0 else price(v,m)
                        a['matched']+=1
                        if b['pid'] in public['local']:
                            a['local']+=1
                    altered['rows'][key]=new
                picks=opportunity(d,500,public['local'],altered,tax,fares)
                if i==0:
                    assert picks==base # exact P0, including ties
                for p in K:
                    old,x=base.get(p),picks.get(p)
                    before=bool(old and old[0]>0)
                    after=bool(x and x[0]>0)
                    a['positive']+=after
                    a['new']+=after and not before
                    a['lost']+=before and not after
                    a['reduced']+=before and after and x[1]<old[1]
                    if after:
                        a['best']=max(a['best'],x[0])
                        a['house']+='/household/' in x[-1]
    cols='known unknown matched unmatched local positive house new lost reduced best'
    save('player','P '+cols,[(i,*(a[k] for k in cols.split())) for i,a in sorted(result.items())])

def finance(rows,state):
    out=[]
    daily=defaultdict(Counter)
    for r in rows:
        d=r['day']
        def post(ref,kind,n):
            if ref[0].startswith('city_'):
                daily[d,ref[0][5:],ref[1]][kind]+=n
        def settle(j,held):
            staple=j['pid'] in K
            if held:
                post(j['payer'],'hold_food' if staple else 'hold_other',-j['goods'])
                if 'reward_payer' in j:
                    post(j['reward_payer'],'fee',-j['reward'])
            else:
                post(('city_private',j['src']),'sale_food' if staple else 'sale_other',j['goods'])
        for j in r['shipment']['jobs']:
            settle(j,True)
        for j in r['received']['jobs']:
            settle(j,False)
        for e in r['arrivals']:
            for j in e['trip']['jobs']:
                settle(j,False)
        for e in r['npc']:
            if 'trip' in e or 'edge' in e:
                f=e['trip']['fare'] if 'trip' in e else e
                post(('city_private',f['dest']),'travel',f['travel'])
                post(('city_public',f['dest']),'tax',f['tax']+f['toll'])
                for j in e.get('trip',{}).get('jobs',[]):
                    settle(j,True)
            elif 'side' in e:
                name='merchant_food' if e['pid'] in K else 'merchant_other'
                if e['side']=='sell':
                    post(('city_private',e['city']),name+'_in',e['gross'])
                else:
                    post(e['payer'],name+'_out',-e['gross'])
                    post(('city_public',e['city']),'tax',e['tax'])
        for e in r['events'][len(state[d-1]['events']):]:
            p=r['contracts'][str(e['id'])]
            for a,b,n,kind in e['legs']:
                post(a,'relay_out',-n)
                post(b,'relay_in',n)
        for k in ('private','public'):
            for c in city:
                eq(state[d-1]['funds'][k][c]+sum(daily[d,k,c].values()),r['funds'][k][c])
    cols='hold_food sale_food hold_other sale_other fee travel tax merchant_food_in merchant_food_out merchant_other_in merchant_other_out relay_out relay_in'
    for lo,hi in windows:
        for c in city:
            for k in ('private','public'):
                bal=[state[d]['funds'][k][c] for d in range(lo-1,hi+1)]
                a=Counter()
                for d in range(lo,hi+1):
                    a.update(daily[d,k,c])
                eq(bal[0]+sum(a.values()),bal[-1])
                out.append((lo,hi,c,k,bal[0],min(bal),bal[-1],*(a[x] for x in cols.split())))
    save('cash','lo hi city account begin minimum end '+cols,out)

def run():
    h,rows=load()
    state={r['day']:r for r in [h['initial']]+rows}
    finance(rows,state)
    player(rows,state)
    series=defaultdict(list)
    dates=defaultdict(list)
    results=defaultdict(Counter)
    constraints=Counter()
    for r in rows:
        d=r['day']
        listed=Counter()
        for key,(_,n,_,_) in r['book'].items():
            place,use,item,side=key.split('/')
            if side=='sell' and use=='free':
                listed[item]+=n
        for c,region in city.items():
            exports={p:listed[p]-r['book'].get(f'{c}/free/{p}/sell',[0,0])[1] for p in K}
            bids={}
            need=gap(r,c)
            wallet=r['funds']['private'][c]
            for p in K:
                f=r['flows'][c].get(p,{})
                if f.get('closing',0)<=1e-9:
                    dates[c,p,'zero'].append(d)
                if need>1e-9:
                    dates[c,p,'short'].append(d)
                if f.get('current_substitute_used',0)>1e-9:
                    dates[c,p,'sub'].append(d)
            for key,v in r['staple'].items():
                place,use,p,side=key.split('/')
                if c!=place or side!='buy':
                    continue
                eq(price(v,M[0]),r['book'][key][2])
                eq(v['urgency'], min(1,v['lead_deficit']/v['lead_requested']) if v['lead_requested'] else 0)
                series[c,p,use].append((d,v))
                if use=='household':
                    bids[p]=(r['book'][key][1],v)
            for i,m in enumerate(M):
                orders=[(n,price(v,m)) for p,(n,v) in sorted(bids.items())]
                n=allocate(wallet,orders)
                cost=sum(q*b for q,b in orders)
                if i==0:
                    base=n
                    fixed=cost
                # One exclusive replacement product, not one demand per live order.
                amount,pid,kind,label=replacement(need,bids,m,wallet,exports)
                constraints[i,kind,label]+=1
                for area in (c,region,'ALL'):
                    a=results[area,i]
                    a.update(dict(days=1,orders=len(orders),qty=sum(q for q,b in orders),affordable=n,
                        reduced=int(n<base),added=cost-fixed,book=cost,need_cost=amount or 0))
                    a[kind]+=1
                    if need>1e-9:
                        a['outside']+=any(any(key.endswith('/free/'+p+'/sell') and not key.startswith(c+'/') for key in r['staple']) for p in K)
    cols='days orders qty affordable reduced added book met unit_cash_ok unit_cash_short unknown need_cost outside'
    save('constraints','P unit_price quantity city_days',[(*k,v) for k,v in sorted(constraints.items())])
    save('budget','area P '+cols,[(*k,*(a[x] for x in cols.split())) for k,a in sorted(results.items())])
    out=[]
    for c in city:
        for p in K:
            for use in sorted({'household'}|{u for x,y,u in series if (x,y)==(c,p)}):
                vs=series[c,p,use]
                out.append((c,p,use,len(vs),*(min((v[k] for d,v in vs),default=None) for k in ('reference','price')),
                    *(max((v[k] for d,v in vs),default=None) for k in ('reference','price')),
                    sum(v['urgency']>=1-1e-9 for d,v in vs),span(dates[c,p,'zero'])[2],span(dates[c,p,'short'])[2],len(dates[c,p,'sub'])))
    save('prices','city pid use days ref_min bid_min ref_max bid_max capped empty_run gap_run sub_days',out)

if __name__=='__main__':
    run()
