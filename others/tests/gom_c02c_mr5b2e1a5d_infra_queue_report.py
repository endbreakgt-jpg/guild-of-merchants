"""Economic windows follow #102. All runs must pass the queue audit first."""
import sys
from collections import Counter, defaultdict
from math import ceil
from pathlib import Path
from statistics import median

from gom_c02c_mr5b2e1a5c_infra_evaluation_build import (
    C, P, FOCUS, COAL, IRON, DIST, WINDOWS, Escrow, daily, actors, cashday, demands,
    moves, industry, coal_routes, close, report, total, opportunities, streak, fill, gap, ratios)
from gom_c02c_mr5b2e1a5d_infra_queue_audit import PREFIX, read, save, replay


def stats(xs):
    values=sorted(xs)
    if not values:
        return dict(p50=None,p95=None,maximum=None)
    return dict(p50=median(values),p95=values[ceil(.95*len(values))-1],maximum=max(values))

def series(label,h,rows,out):
    prev=h['initial']
    ledger=Escrow()
    cities=defaultdict(list)
    people=defaultdict(list)
    products=defaultdict(list)
    days=[]
    cash=defaultdict(list)
    known=[]
    history={}
    for r,macro in zip(rows,daily(h,rows),strict=True):
        d=r['day']
        for a,t in actors(prev,r):
            people[a].append(t)
        for item in cashday(label,prev,r,ledger):
            cash[item['city']].append(item)

        history.update({(d,a['id']):a for a in r['fleet']})
        routes=list(coal_routes(label,r,history))
        out['coal'].extend(routes)
        fields=demands(r)
        for key,entry in r['morning']['book'].items():
            c,role,p,side=key.split('/')
            fields[c,p][side]+=entry[1]
        for kind,j in moves(r):
            fields[j['dest'],j['pid']][kind]+=j['quantity']
        for e in r['npc']:
            if e.get('side')=='buy':
                fields[e['city'],e['pid']]['merchant']+=e['quantity']
        for j in r['bg'].values():
            fields[j['dest'],j['pid']]['pending']+=j['quantity']
        day=industry(r)
        for c in C:
            tiers=r['detail']['classes'][c+':DG01']
            w,u=[sum(t['current'][k] for t in tiers.values()) for k in ('wanted','unmet')]
            city=Counter(wanted=w,unmet=u,net=macro['net'][c])
            for p in P+FOCUS:
                x=fields[c,p]
                free,assigned,held,stock=r['stock'][c].get(p,[0,{},0,0])
                x['zero']=int(stock<=1e-9)
                x['protected']=held
                x['blocked']=int(free<=held+1e-9 and x['sell']>0)
                x['arr']=sum(x[k] for k in ('background','direct','relay','merchant'))
                products[c,p].append(x)
                if p in P:
                    city.update(zero=x['zero'],blocked=x['blocked'],protected=held)
                if p==COAL and c=='RE0016':
                    day['coal_arr']=x['arr']
                    close(x['arr'],sum(j['qty'] for j in routes if j['dest']==c))
            cities[c].append(city)

            day.update(city)
        day['iron_arr']=sum(j['qty'] for j in routes if j['purpose']==IRON)
        known.append(macro['known'])
        day.update(positive=len(known[-1]),zero_days=int(not known[-1]))
        t=report.daily(label,r)
        day.update({k:t[k] for k in ('sent','arrived','seller','fare','delayed','resumed')})
        day.update({'reject_'+k:v for k,v in r['shipment'].get('rejected',r['shipment'].get('skipped',{})).items()})
        day.update(shipment_value=sum(j['goods'] for j in r['shipment']['jobs']))
        days.append(day)
        detail=ratios(day)
        for k in ('reject_purpose','reject_capacity','reject_route'):
            detail.setdefault(k,None)
        out['economy'].append(dict(mode=label,day=d,**detail))
        prev=r
    for lo,hi in WINDOWS:
        sl=slice(lo-120,hi-119)
        tag=dict(mode=label,lo=lo,hi=hi)
        data=total(days[sl])
        if lo==120 and hi==179:
            for k,v in data.items():
                close(v,sum(total(days[i:i+20])[k] for i in range(0,60,20)))
        for k in ('pending','waiting','max_age','open_contracts'):
            data['end_'+k]=report.daily(label,rows[hi-120])[k]
        data.update({k:v for k,v in opportunities(known[sl]).items() if k not in data})
        samples=[report.daily(label,r) for r in rows[sl]]
        start=len(rows[lo-121]["bg"]) if lo>120 else 0
        assert data["sent"]-data["arrived"]==samples[-1]["pending"]-start
        perf={}
        for k in ("us","logistics_us"):
            v=sorted(t[k] for t in samples)
            perf.update({k+"_p50":median(v),k+"_p95":v[ceil(.95*len(v))-1],k+"_max":max(v)})
        for k in ("pending","waiting","max_age","open_contracts","max_wait","candidates","rebuilds"):
            perf["peak_"+k]=max((t[k] for t in samples if t[k]!=None),default=None)
        data.update({k:v for k,v in perf.items() if k.startswith(('us_','logistics_','peak_')) and v is not None})
        for k in ('reject_purpose','reject_capacity','reject_route','peak_rebuilds'):
            data.setdefault(k,None)
        out['comparison'].append(dict(**tag,**ratios(data)))
        for c,seq in cities.items():
            x=total(seq[sl])
            left,best,right=streak([t['wanted']>0 and t['unmet']>.5*t['wanted'] for t in seq[sl]])
            out['cities'].append(dict(**tag,city=c,**x,fill=fill(x['wanted'],x['unmet']),
                                      left=left,longest=best,right=right))
            b=cash[c][sl]
            vals={k:sum(t[k] for t in b) for k in 'net shipped paid origin via destination materials maintenance supplement'.split()}
            start=cash[c][lo-121]['held'] if lo>120 else 0
            close(vals['shipped']-vals['paid'],b[-1]['held']-start)
            out['settlement'].append(dict(**tag,city=c,**vals,
                produces=' '.join(p for p in P if any(t['rated'] for t in products[c,p])),
                minimum=min(t['cash'] for t in b),end=b[-1]['cash'],peak=max(t['held'] for t in b),
                held=b[-1]['held']))
        for actor,seq in people.items():
            x=total(seq[sl])
            assert sum(x[k] for k in ('empty','mixed','bulk','other','still'))==hi-lo+1
            out['npc'].append(dict(**tag,actor=actor,**x))
        for (c,p),seq in products.items():
            part=seq[sl]
            g=gap([(i,t['buy'],t['arr']) for i,t in enumerate(part,lo)])
            x=total(part)
            sources=[a for a in C if any(t['rated'] for t in products[a,p]) and (a,c) in DIST]
            distance=min((DIST[a,c][0][0] for a in sources),default=None)
            band='NA' if distance is None else 'local' if not distance else '1-2' if distance<=2 else '3-5' if distance<=5 else '6+'
            out['products'].append(dict(**tag,city=c,pid=p,band=band,distance=distance,
                **{k:x[k] for k in 'need rated buy zero direct relay merchant background arr'.split()},
                pending=part[-1]['pending'],**g))


def summarize(mode,raw,out):
    days=raw['daily']
    cargo=raw['cargo']
    for lo,hi in WINDOWS:
        tag=dict(mode=mode,lo=lo,hi=hi)
        part=days[lo-120:hi-119]
        comp=next(x for x in out['comparison'] if all(x[k]==v for k,v in tag.items()))
        for field in ('sent','arrived','delayed','resumed'):
            assert comp[field]==sum(r[field] for r in part)
        for field in ('held_edges','held_ticks','expired','pairs_passed','pass_entries','late_pairs',
                      'late_entries','morning','bid','pairs','no_supply','iron_sent'):
            comp[field]=sum(r[field] for r in part)
        for field in ('held_goods','held_fee','pending20','oldest_wait'):
            comp[field]=part[-1][field]
        comp['longest_total']=max(x['oldest_wait'] for x in part)
        comp['waiting_days']=sum(r['waiting'] for r in part)
        comp['peak_goods']=max(r['held_goods'] for r in part)
        comp['end_transit']=part[-1]['pending']-part[-1]['waiting']
        comp['below70']=sum(r['fill']<70 for r in out['cities'] if all(r[k]==v for k,v in tag.items()))
        comp['npc_cash']=sum(r['cash_change'] for r in out['npc'] if all(r[k]==v for k,v in tag.items()))
        edges=defaultdict(list)
        for r in raw['edges']:
            if lo<=r['day']<=hi:
                edges[r['edge']].append(r)
        assert len(edges)==30
        for edge,seq in edges.items():
            counts={k:sum(x[k] for x in seq) for k in
                    'added expired used held saved upstream processed new denied late'.split()}
            assert counts['upstream']-counts['processed']==seq[-1]['closing']-seq[0]['opening']
            duration = hi-lo+1
            start_ticks = seq[0]['end_ticks']-seq[0]['added']+seq[0]['used']+seq[0]['expired']
            assert start_ticks+counts['added']-counts['expired']-counts['used']==seq[-1]['end_ticks']
            out['roads'].append(dict(**tag,edge=edge,**counts,opening=seq[0]['opening'],
                start_ticks=start_ticks, use_pct=100*counts['used']/(start_ticks+counts['added']),
                in_day=counts['upstream']/duration, out_day=counts['processed']/duration,
                size5_capacity_day=counts['added']/40/duration,
                closing=seq[-1]['closing'],peak=max(x['closing'] for x in seq),
                end_ticks=seq[-1]['end_ticks'],waiting_days=sum(x['closing'] for x in seq)))
        cohorts=[j for j in cargo if lo-1<=j['start']<hi]
        assert len(cohorts)==comp['sent']
        for name,group in [('delivered',[j for j in cohorts if j['arrival']]),
                           ('censored',[j for j in cohorts if not j['arrival']])]:
            out['cohorts'].append(dict(**tag,status=name,units=len(group),
                within10=sum(bool(j['arrival']) and j['elapsed']<=10 for j in group if j['start']<=169),
                exposure10=sum(j['start']<=169 for j in group),wait20=sum(j['wait']>=20 for j in group),
                **{k+'_'+q:v for k in ('wait','elapsed') for q,v in stats([j[k] for j in group]).items()}))
        for src in sorted({r['src'] for r in raw['pairs']}):
            rs=[r for r in raw['pairs'] if r['src']==src and lo<=r['day']<=hi]
            outcomes=Counter(r['status'] for r in rs)
            assert sum(outcomes.values())==len({r['day'] for r in rs})
            capacity_cases = [r for r in rs if r['status']=='capacity']
            before = sum(r['charged']<40 for r in capacity_cases)
            out['causes'].append(dict(**tag,src=src,decisions=len(rs),absent=comp['bid']-len(rs),
                **{k:outcomes[k] for k in 'local protection route price funds capacity hold competition selected'.split()},
                short_at_charge=before,spent_on_resume=len(capacity_cases)-before,
                simultaneous_hold=sum(r.get('hold',0) for r in rs),
                first_capacity=sum('capacity' in r.get('p1_blocked','') for r in rs),
                second_capacity=sum('capacity' in r.get('p2_blocked','') for r in rs),
                units=sum(r['accepted'] for r in rs)))
        assert comp['pairs']==sum(x['decisions'] for x in out['causes'] if all(x[k]==v for k,v in tag.items()))
        for purpose in sorted({j['purpose'] for j in cargo if j['pid']==COAL and j['dest']=='RE0016'} | {IRON}):
            group=[j for j in cohorts if j['pid']==COAL and j['dest']=='RE0016' and j['purpose']==purpose]
            delivered=[r for r in out['coal'] if r['mode']==mode and lo<=r['day']<=hi and r['dest']=='RE0016' and r['purpose']==purpose]
            out['iron'].append(dict(**tag,purpose=purpose,shipped=len(group),wait=sum(j['wait'] for j in group),
                pending179=sum(not j['arrival'] for j in group),
                background=sum(r['qty'] for r in delivered if r['kind']=='background'),
                direct=sum(r['qty'] for r in delivered if r['kind']=='direct'),
                relay=sum(r['qty'] for r in delivered if r['kind']=='relay'),
                merchant=sum(r['qty'] for r in delivered if r['kind'].startswith('NPC'))))


def competing(mode,raw,rows,out):
    for pair in raw['pairs']:
        if pair['status']!='competition':
            continue
        d=pair['day']
        events=rows[d-120]['shipment']
        for turn in (1,2):
            for entry in pair['p'+str(turn)+'_prior'].split():
                stage,rank,bid,sid,amount=map(int,entry.split('/'))
                j=next(j for j in events['jobs'] if j['buy_id']==bid and j['sell_id']==sid)
                overlap=[]
                if j['path']['edges'][0]==pair['edge']:
                    overlap.append('edge')
                if j['sell_id']==pair['sell_id']:
                    overlap.append('sell')
                if j['payer'][:2]==['city_private','RE0016']:
                    overlap.append('cash')
                assert overlap
                out['competitors'].append(dict(mode=mode,day=d,src=pair['src'],turn=turn,
                    iron_rank=pair['rank'],shared=' '.join(overlap),prior_turn=stage,prior_rank=rank,
                    prior_src=j['src'],dest=j['dest'],purpose=j['purpose'],pid=j['pid'],
                    qty=amount,edge=j['path']['edges'][0],ticks=j['size']*8*amount))
    # Supply reaching 16 for a different purpose must not count as an IRON delivery.
    for j in raw['cargo']:
        if j['dest']=='RE0016' and j['pid']==COAL:
            events=[]
            for r in rows:
                for key,k,src,dest,_,_ in r['received']['edges']:
                    if key==j['job']:
                        events.append(str(r['day'])+'/'+k+'/'+dest)
            out['coal_legs'].append(dict(j,arrivals=' '.join(events)))


def build(folder,modes):
    out=defaultdict(list)
    for mode in modes:
        h,rows,f=read(folder,mode,60)
        raw=replay(h,rows,60,mode)
        series(mode,h,rows,out)
        summarize(mode,raw,out)
        competing(mode,raw,rows,out)
        windows = [x for x in out['comparison'] if x['mode']==mode]
        for k in ('sent','arrived','delayed','held_edges','held_ticks','waiting_days','expired',
                  'pairs','pass_entries','late_pairs','bid','iron_sent','iron_arr','coal_only','npc_cash'):
            close(sum(x[k] for x in windows[:3]),windows[-1][k])
        for r in out['settlement']:
            if r['mode']==mode:
                assert r['held']>=0
        for r in windows:
            close(r['held_goods'],sum(x['held'] for x in out['settlement'] if
                  (x['mode'],x['lo'],x['hi'])==(mode,r['lo'],r['hi'])))
    for lo,hi in WINDOWS:
        far=[x for x in out['products'] if (x['lo'],x['hi'])==(lo,hi) and x['band']=='6+' and x['pid'] in P and x['first']]
        common=set.intersection(*[{(x['city'],x['pid']) for x in far if x['mode']==m} for m in modes])
        for m in modes:
            part=[x for x in far if x['mode']==m]
            out['remote'].append(dict(mode=m,lo=lo,hi=hi,demand=len(part),hit=sum(bool(x['arrival']) for x in part),
                common=len(common),common_hit=sum(bool(x['arrival']) and (x['city'],x['pid']) in common for x in part)))
    for name,table in out.items():
        save(name,table)


if __name__=='__main__':
    build(Path(sys.argv[1]),sys.argv[2:])
