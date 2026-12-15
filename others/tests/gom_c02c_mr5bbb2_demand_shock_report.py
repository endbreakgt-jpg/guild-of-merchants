"""Complement the common PR83 report with a DG10 and barley ledger."""
import sys
from collections import Counter,defaultdict
from pathlib import Path
from gom_c02c_mr5bbb2_demand_shock_check import ALE,CITY,DRINKS,eq,model,read,wanted
from gom_c02c_mr5bba_scale_trace import save
from gom_c02c_mr5b1_opportunities import sizes

raw,out = map(Path,sys.argv[1:])
out.mkdir(exist_ok=True)
scales = {'RE0003':.6,'RE0009':2,'RE0024':1.2}
barley = 'PR022'
focus = (*DRINKS,barley)
daily,summary,by_tier,transport = [],[],[],[]
control = read(raw/'S0.jsonl')[1]
opening = read(raw/'S2.jsonl')[0]['opening_prices']


def period(day):
    return 'before' if day<134 else 'shock' if day<144 else 'after'


def trade(events,stats):
    for e in events:
        if 'side' in e and e['pid'] in focus and e['day']<164:
            v = stats[e['day'],e['city'],e['pid']]
            side = 'merchant_purchase' if e['side']=='sell' else 'merchant_sale'
            v[side] += e['quantity']
            v[side+'_G'] += e['gross']


def ship(job,kind,stats):
    p = job['pid']
    if p not in focus:
        return
    d,eta,n = job['departure_day'],job['eta'],job['quantity']
    if d<164:
        v = stats[d,job['src'],p]
        v[kind+'_sent'] += n
        v[kind+'_capacity_days'] += n*sizes[p]*(eta-d)
    if eta<=164:
        v = stats[eta,job['dest'],p]
        v[kind+'_in'] += n
        v[kind+'_G'] += job['goods']
    transport.append(dict(mode=name,kind=kind,src=job['src'],dest=job['dest'],day=d,
        eta=eta,pid=p,n=n,price=job['ask'],purpose=job['purpose']))


for name in ['S0','S2']:
    h,rows = read(raw/(name+'.jsonl'))
    stats = defaultdict(Counter)
    prices = rows[0]['reference'].copy()
    prices[CITY] = opening
    previous = h['initial']['book']
    for f,base in zip(rows,control,strict=True):
        d = f['day']
        factor = 3 if name=='S2' and 134<=d<144 else 1
        for k in ('stock','flows','reference','funds','receipts','plan'):
            assert f[k]==base[k],(k,d)
        planned = model.price_plans({(c,p):v for c,goods in prices.items() for p,v in goods.items()})
        for c in f['stock']:
            ordinary = wanted(planned,c,1)
            actual = wanted(planned,c,factor if c==CITY else 1)
            for p in focus:
                v = stats[d,c,p]
                flow = f['flows'][c].get(p,Counter())
                free,assigned,protected,total = f['stock'][c].get(p,[0,{},0,0])
                v.update(samples=1,stock=total,free=free,assigned=sum(assigned.values()),
                    protected=protected,unprotected=max(0,free-protected),empty=int(total<1e-8),
                    ref=f['reference'][c].get(p,0),normal=flow['current_normal_used'],
                    substitute=flow['current_substitute_used'],output=flow['processing_output'],
                    input_used=flow['processing_input'])
                if p in DRINKS:
                    v.update(ordinary=ordinary[p],wanted=actual[p],extra=actual[p]-ordinary[p],
                        short_before_sub=actual[p]-v['normal'])
                if p==ALE and c in scales:
                    used = f['flows'][c][barley]['processing_input']
                    eq(1.3*v['output'],used)
                    v.update(active=int(v['output']>0),barley_used=used,
                        barley_nominal_gap=max(0,1.3*.65*scales[c]-used))
        for tier in ('low','mid','high'):
            _,u,_,shares = planned[CITY,'DG10',tier]
            for p in DRINKS:
                q = u*shares[p]/model.k[p]
                by_tier.append(dict(mode=name,day=d,tier=tier,pid=p,ordinary=q,
                    wanted=q*(factor if p==ALE else 1)))
        prices = f['reference']
        for r in f['receipts'].values():
            if r['pid'] in focus:
                stats[d,r['city'],r['pid']]['reserved'] += r['remaining']
        for k,(oid,n,price,start) in f['book'].items():
            c,use,p,side = k.split('/')
            if p not in focus:
                continue
            v = stats[d,c,p]
            if side=='buy':
                v.update(buy=n,bids=1,bid=price,age=d-start,lead=f['sources'][k][2])
                if use.endswith(':ALE'):
                    v['brew_buy'] += n
                if c==CITY and p==ALE and use=='household':
                    sellers = [s.split('/')[0] for s in f['book'] if s.endswith('/PR007/sell')]
                    adjacent = [s for s in sellers if s in h['graph']['adj'][c]]
                    v.update(sellers=len(sellers),adjacent=len(adjacent),
                        cash_short=int(f['funds']['private'][c]<price),cap_short=int(sizes[p]>40))
            else:
                v.update(sell=n,asks=1,ask=price)
        for k,order in previous.items():
            c,_,p,side = k.split('/')
            if p in focus and f['book'].get(k,[None])[0]!=order[0]:
                stats[d,c,p][side+'_ended'] += 1
        previous = f['book']
        trade(f['events']+f['npc'],stats)
        for e in f['npc']:
            for j in e.get('trip',{}).get('jobs',[]):
                ship(j,'carrier',stats)
        for j in f['background'][0]['jobs']:
            ship(j,'background',stats)
    sums = defaultdict(Counter)
    for (d,c,p),v in sorted(stats.items()):
        if c==CITY or (c in scales and p in (ALE,barley)):
            daily.append(dict(mode=name,day=d,city=c,pid=p,**v))
        for scope in (c,'national'):
            if scope in (*scales,'national','RE0001','RE0007'):
                sums[period(d),scope,p].update(v)
    for (label,c,p),v in sums.items():
        summary.append(dict(mode=name,period=label,city=c,pid=p,**v))

for key,table in [('detail',daily),('comparison',summary),('classes',by_tier),('shipments',transport)]:
    for row in table:
        for k,v in row.items():
            if isinstance(v,float):
                row[k] = round(v,8)
    save(out/(key+'.csv'),table)
