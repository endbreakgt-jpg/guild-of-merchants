"""Read audited #91-format files. No simulation or replay of gameplay."""
import csv,json,sys,math,hashlib
from collections import Counter,defaultdict
from pathlib import Path
from statistics import median
from gom_c02c_mr5b2e1a2_carrier_position_check import MODES,HOMES,PREFIX,check,placement
from gom_c02c_mr5b2d_logistics_evaluation_check import opportunity,household,inputs,convert,ratio,eq

source=Path(__file__).with_name('gom_c02c_mr5b2e1a1_order_dispatch_cases.csv')
fixed={(int(r['day']),r['city']) for r in csv.DictReader(source.open()) if r['cohort']=='order_low'}
assert len(fixed)==104
prior_short={(int(r["day"]),r["city"]) for r in csv.DictReader(source.open())}
assert len(prior_short)==620


def gap(ds,lo,hi):
    bounds=[lo-1]+sorted(set(d for d in ds if lo<=d<=hi))+[hi+1]
    return max(b-a-1 for a,b in zip(bounds,bounds[1:]))


def summarize(h,rows):
    end=rows[-1]['day']
    byday={r['day']:r for r in [h['initial']]+rows}
    counters=defaultdict(Counter)
    streak=Counter()
    demand=[]
    bookings=defaultdict(list)
    empties=defaultdict(list)
    deliveries=defaultdict(list)
    closures=defaultdict(float)
    events=[]
    turns=[]
    for r in rows:
        d=r['day']
        c=counters[d]
        detail=r['detail']
        for k,tiers in detail['classes'].items():
            if not k.endswith(':DG01'):
                continue
            city=k.split(':')[0]
            for tier in tiers.values():
                household(tier)
            want,miss=[sum(t['current'][f] for t in tiers.values()) for f in ('wanted','unmet')]
            baseline=(d,city) in fixed
            short=miss>1e-9
            streak[city]=streak[city]+1 if short else 0
            c.update(wanted=want,unmet=miss,short=int(short),fixed=int(baseline),
                     fixed_short=int(baseline and short),outside_short=int(not baseline and short))
            if d<=179:
                c["new_short"]+=int(short and (d,city) not in prior_short)
                c["resolved"]+=int(not short and (d,city) in prior_short)
            c['max_run']=max(c['max_run'],streak[city])
            demand.append([d,city,int(baseline),want,miss,streak[city]])
        for recipe in detail['industry']['recipes'].values():
            for row in recipe['inputs'].values():
                inputs(row)
                c['input_short']+=row['unmet']
        public=detail['public']
        for dest,(note,tax,fares) in public['remote'].items():
            picks=opportunity(d,r['player']['cash'],public['local'],note,tax,fares)
            if picks is not None:
                c['known']+=1
                c['offers']+=sum(bool(x and x[0]>0) for x in picks.values())
        decisions={e['actor']:e for e in r['decisions']}
        for i in HOMES:
            e=decisions[i]
            s=e.get('position')
            if s:
                c['eligible']+=1
                c['paths']+=s['paths']
                c['evaluated']+=s['known']
                c['none_known']+=int(not s['known'] and s['missing']>0)
                c['partial']+=int(s['known']>0 and s['missing']>0)
                c['fallback']+=int(not s['best'])
                c.update(s['excluded'])
                turns.append([d,i,e['reason'],s])
        for event in r['npc']:
            if 'trip' not in event:
                continue
            t=event['trip']
            i=t['actor']
            if t['jobs']:
                c['loaded']+=1
                c['mixed']+=int(len(t['jobs'])>1)
                bookings[i].append((d,'direct',[j['job_id'] for j in t['jobs']]))
            else:
                e=decisions[i]
                c['empty']+=1
                c['empty_cost']+=t['fare']['total']
                c['adopted']+=int(e['reason']=='reposition')
                empties[i].append((t,e))
        for arrival in r['arrivals']:
            t=arrival['trip']
            if t['jobs']:
                deliveries[t['dest']].append(d)
                closures[d,t['actor']]+=sum(j['reward'] for j in t['jobs'])-t['fare']['total']
        for e in r['events'][len(byday[d-1]['events']):]:
            p=r['contracts'][str(e['id'])]
            if e['event']=='accept':
                for job in p['jobs']:
                    bookings[job['actor']].append((d,'relay',[p['job_id']]))
            if e['event']=='deliver':
                deliveries[p['dest']].append(d)
            if e['event'] in ('deposit','deliver'):
                leg=int(e['event']=='deliver')
                j=p['jobs'][leg]
                closures[d,j['actor']]+=p['price'][('first','second')[leg]]-j['spent']-j.get('empty_spent',0)
    assert len({(x[0],x[1]) for x in demand})==len(demand)==24*len(rows)
    for i,seq in empties.items():
        for index,(t,e) in enumerate(seq):
            d=t['departure_day']
            a=t['eta']
            nxt=seq[index+1][0] if index+1<len(seq) else None
            until=nxt['departure_day'] if nxt else end+1
            sold=[x for x in bookings[i] if a<=x[0]<until]
            outcome=convert(a,[x[0] for x in bookings[i]],until,end)
            b=e.get('position',{}).get('best',{})
            status=None
            if b and a<=end:
                opening=byday[a]['morning']['book']
                status=all(opening.get(j[side],[None])[0]==j[side+'_id']
                           for j in b['cart'] for side in ('sell','buy'))
            actual=None
            if b and sold:
                first=byday[sold[0][0]]
                jobs=[j for x in first['npc'] if x['actor']==i for j in x.get('trip',{}).get('jobs',[])]
                actual={(j['buy_id'],j['sell_id']) for j in jobs}=={(j['buy_id'],j['sell_id']) for j in b['cart']}
            events.append(dict(actor=i,day=d,src=t['src'],dest=t['dest'],eta=a,reason=e['reason'],
                               cost=t['fare']['total'],forecast=b,opening_ids=status,first_same_ids=actual,
                               reverse=bool(nxt and until==a and nxt['dest']==t['src']),
                               next_empty=until if nxt else None,booked=sold,outcome=outcome))
    periods=[]
    for lo,hi in [(d,d+19) for d in range(120,end-18,20)]+[(120,end)]:
        span=range(lo,hi+1)
        totals=Counter()
        for d in span:
            totals.update(counters[d])
        totals['max_run']=max(counters[d]['max_run'] for d in span)
        assert totals['eligible']==totals['adopted']+totals['fallback']
        costs=sorted(byday[d]['detail']['elapsed'] for d in span)
        holdings={}
        for a in byday[hi]['fleet']:
            i=a['id']
            if i in HOMES:
                holdings[i]=dict(cash=a['cash'],completed=sum(closures[d,i] for d in span),
                                 empty=sum(e['cost'] for e in events if e['actor']==i and e['day'] in span))
        rates={}
        for reason in ('all','reposition','return','explore'):
            group=[e['outcome'] for e in events if e['day'] in span and reason in ('all',e['reason'])]
            hit=sum(isinstance(x,int) for x in group)
            miss=group.count('miss')
            rates[reason]=dict(hit=hit,miss=miss,moving=group.count('moving'),censored=group.count('censored'),
                               rate=ratio(hit,hit+miss))
        periods.append(dict(lo=lo,hi=hi,counts=dict(totals),conversion=rates,actors=holdings,
                            delivery_gap={c:gap(deliveries[c],lo,hi) for c in sorted(streak)},
                            usec=[median(costs),costs[math.ceil(.95*len(costs))-1],costs[-1]]))
    return dict(periods=periods,turns=turns,empty=events,demand=demand)


def generate(file,mode,n):
    h,rows=check(file,n,mode)
    report=summarize(h,rows)
    if mode in MODES[2:]:
        report['placement']=h['initial']['launch']['placement']
    return report


if __name__=='__main__':
    assert __debug__
    folder,out=map(Path,sys.argv[1:3])
    n=int(sys.argv[3])
    for label in sys.argv[4:]:
        file=folder/(label+'.jsonl')
        mode=MODES[int(label[1])] if label!='B91' else None
        data=generate(file,mode,n)
        data['sha256']=hashlib.file_digest(file.open('rb'),'sha256').hexdigest()
        (out/(label+'.json')).write_text(json.dumps(data,sort_keys=True,allow_nan=False)+'\n')
