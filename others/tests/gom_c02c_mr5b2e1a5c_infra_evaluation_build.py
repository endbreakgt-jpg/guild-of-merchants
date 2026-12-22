"""Aggregate audited files only. No changes to the simulation or observation runner."""
import re
from collections import Counter, defaultdict
from math import ceil
from statistics import median
from pathlib import Path
import json
import sys

from gom_c02c_mr5b2e1a5c_infra_evaluation_audit import (
    audit, report, close, save, Escrow, immediate, MODES, PREFIX)
from gom_c02c_mr5b2e1a3_carrier_evaluation_audit import daily
from gom_c02c_mr5b2e1a3_carrier_evaluation_metrics import streak, opportunities, fill
from gom_c02c_mr5b2e1a4a_bulk_network_flow import demands, gap, C, P, E
from gom_c02c_mr5b2e1a4a_bulk_network_static import paths
from gom_c02c_mr5b2e1b1_tool_supply_model import limits
from gom_c02c_mr5b2e1b1_tool_supply_supply import moves

FOCUS = 'PR006 PR024 PR083 PR072 PR008'.split()
COAL = 'PR053'
IRON = 'industry:RE0016:IRON'
DIST = paths(C,E)
WINDOWS = [(120,139),(140,159),(160,179),(120,179)]


def actors(prev,r):
    relay = {task['actor']:j for j in r['contracts'].values()
             for task in j['jobs'] if not task['done']}
    cash = {a['id']:a['cash'] for a in prev['fleet']}
    for a in r['fleet']:
        who=a['id']
        cargo=Counter()
        if a['enroute']:
            if who not in relay and 'carrier_job' not in a:
                cargo.update(a['cargo'])
            elif 'carrier_job' in a:
                for j in a['carrier_job']['jobs']:
                    cargo[j['pid']]+=j['quantity']
            elif relay[who]['holder']==who:
                j=relay[who]
                cargo[j['pid']]=j['quantity']
        bulk=sum(n*audit.sizes[p] for p,n in cargo.items() if p in P)
        other=sum(n*audit.sizes[p] for p,n in cargo.items() if p not in P)
        assert bulk+other<=a['cap']
        state=('bulk' if bulk else 'empty')
        if other:
            state='mixed' if bulk else 'other'
        if not a['enroute']:
            state='still'
        yield who,Counter({state:1,'cash_change':a['cash']-cash[who]})


def industry(r):
    ind=r['detail']['industry']
    iron=ind['recipes']['RE0016:IRON:1']
    fraction,binding=limits(iron['inputs'])
    close(fraction*iron['desired'],iron['output'])
    t=Counter(iron=iron['output'],coal_used=iron['inputs'][COAL]['used'],
              coal_only=int(binding==[COAL]),coal_binding=int(COAL in binding))
    for site,x in ind['recipes'].items():
        if site.startswith('RE0016:') and x['product_id']=='PR057':
            t['tools']+=x['output']
        for claim in x['inputs'].values():
            t.update(input_want=claim['desired'],input_used=claim['used'])
    for site,x in ind['base'].items():
        if site.endswith(':B_GRAIN'):
            tool=ind['maintenance'][site+':PR057:maintenance']
            close(x['equipment'],.5+.5*tool['fulfillment'])
            key=site[:6]+'/industry:'+site+'/PR057/buy'
            t.update(grain_sites=1,equipment_sum=x['equipment'],tool_use=tool['used'],
                     tool_bid=r['morning']['book'].get(key,[0,0])[1])
    return t


def purchases(prev,r):
    # Goods cost at reservation (not again at receipt), or at spot trade.
    for j in r['shipment']['jobs']:
        yield j['payer'],j['purpose'],j['pid'],j['goods']
    for key,j in r['contracts'].items():
        if key not in prev['contracts']:
            yield j['payer'],j['purpose'],j['pid'],j['price']['goods']
    for e in r['npc']:
        if 'trip' in e:
            for j in e['trip']['jobs']:
                yield j['payer'],j['purpose'],j['pid'],j['goods']
        elif e.get('side')=='buy':
            yield e['payer'],e['purpose'],e['pid'],e['gross']


def coal_routes(label,r,history):
    for kind,j in moves(r):
        if j['pid']!=COAL:
            continue
        if kind=='relay':
            path=j['request']['path']
        elif 'path' in j:
            path=j['path']['cities']
        else:
            path=[j['src'],j['dest']]
        yield dict(mode=label,day=r['day'],kind=kind,src=j['src'],dest=j['dest'],
                   qty=j['quantity'],purpose=j['purpose'],route=' '.join(path))
    for e in r['npc']:
        if e.get('side')=='buy' and e['pid']==COAL:
            for lot in e['fifo']:
                route=[lot['city']]
                for day in range(lot['day'],r['day']):
                    a=history.get((day,e['actor']))
                    if not a or not a['cargo'].get(COAL):
                        route=[]
                        break
                    assert a['city']==route[-1]
                    if a['enroute'] and a['arrival_day']==day+1:
                        route.append(a['dest'])
                assert not route or route[-1]==e['city']
                yield dict(mode=label,day=r['day'],kind=e['actor'],src=lot['city'],
                           dest=e['city'],qty=lot['quantity'],purpose=e['purpose'],route=' '.join(route))


def roads(label,r,old,ledger):
    s=r['shipment']
    used=Counter()
    waiting=Counter()
    for j in s['jobs']:
        if label=='I2':
            used[j['path']['edges'][0]]+=8*j['size']
        else:
            used[j['route']]+=j['quantity']
    for key in s.get('resumed',[]):
        j=old['bg'][str(key)]
        used[j['path']['edges'][j['index']]]+=8*j['size']
    for j in r['bg'].values():
        if j['state']=='waiting':
            waiting[j['path']['edges'][j['index']]]+=1
    for edge,v in audit.rate.items():
        if label=='I2':
            start=old.get('shipment',{}).get('ticks',{}).get(edge,0)
            expired=max(0,start+v-max(80,7*v))
            close(start+v-expired-used[edge],s['ticks'][edge])
            generated=v
        else:
            generated=s['slots'].get(edge,0)
            expired=generated-used[edge]
            assert expired>=0
        ledger[edge].append(Counter(generated=generated,expired=expired,used=used[edge],
                                    queued=waiting[edge],end=s['ticks'][edge]))


def cashday(label,prev,r,ledger):
    day=r['day']
    sent=r['shipment']['jobs']
    paid=r['received']['jobs']
    held=ledger.step(day,sent,paid,r['bg'],r['receipts'])
    cash=r['funds']['private']
    alt=immediate(cash,held,sum(j.get('freight',0) for j in r['bg'].values()))
    stats=defaultdict(Counter)
    for j in sent:
        stats[j['src']]['shipped']+=j['goods']
    for j in paid:
        stats[j['src']]['paid']+=j['goods']
    for key,edge,a,b,x,y in r['received'].get('edges',[]):
        j=ledger.jobs[key]
        stats[a]['origin' if a==j['src'] else 'via']+=x
        stats[b]['destination' if b==j['dest'] else 'via']+=y
    for payer,purpose,pid,value in purchases(prev,r):
        if payer[0]=='city_private' and purpose.startswith('industry:'):
            site=purpose.split(':',1)[1]+':'+pid
            ind=r['detail']['industry']
            category='materials'
            if site+':maintenance' in ind['maintenance']:
                category='maintenance'
            elif site+':supplement' in ind['supplements']:
                category='supplement'
            stats[payer[1]][category]+=value
    for c in C:
        x=stats[c]
        yield dict(mode=label,day=day,city=c,cash=cash[c],net=cash[c]-prev['funds']['private'][c],
                   held=held[c],immediate=alt[c] if label=='I2' else None,
                   **{k:x[k] for k in 'shipped paid origin via destination materials maintenance supplement'.split()})


def total(rows):
    out=Counter()
    for x in rows:
        out.update(x)
    return out


def latency(ledger):
    jobs=[]
    grouped=defaultdict(list)
    for key,j in ledger.jobs.items():
        end=ledger.paid.get(key)
        spent=(end or 179)-j['departure_day']
        days=j['path']['days']
        x=dict(job=key,contract=j['contract'],src=j['src'],dest=j['dest'],pid=j['pid'],
               shipped=j['departure_day'],paid=end,goods=j['goods'],D=days,
               elapsed=spent,extra=spent-days if end else None)
        if end:
            assert spent>=days
        jobs.append(x)
        grouped[j['contract']].append(x)
    contracts=[]
    for key,part in grouped.items():
        end=max(x['paid'] or 0 for x in part) if all(x['paid'] for x in part) else None
        start=part[0]['shipped']
        contracts.append(dict(contract=key,shipped=start,paid=end,elapsed=(end or 179)-start,
                              units=len(part),held=sum(x['goods'] for x in part if not x['paid'])))
    save('jobs',jobs)
    save('contracts',contracts)
    for kind,items,field in [('jobs',jobs,'elapsed'),('route',jobs,'D'),('extra',jobs,'extra'),
                             ('contracts',contracts,'elapsed')]:
        for done in (True,False):
            v=sorted(x[field] for x in items if bool(x['paid'])==done and x[field]!=None)
            if v:
                print(kind,done,len(v),median(v),v[ceil(.95*len(v))-1],max(v))


def series(label,h,rows,out):
    prev=h['initial']
    ledger=Escrow()
    road=defaultdict(list)
    cities=defaultdict(list)
    people=defaultdict(list)
    products=defaultdict(list)
    days=[]
    cash=defaultdict(list)
    known=[]
    history={}
    for r,macro in zip(rows,daily(h,rows),strict=True):
        d=r['day']
        roads(label,r,prev,road)
        for a,t in actors(prev,r):
            people[a].append(t)
        for item in cashday(label,prev,r,ledger):
            cash[item['city']].append(item)
            out['balances'].append(item)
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
            out['local'].append(dict(mode=label,day=d,city=c,**city,fill=fill(w,u)))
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
    if label=='I2':
        latency(ledger)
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
                held=b[-1]['held'],adjusted_min=min(t['immediate'] for t in b) if label=='I2' else None,
                adjusted_end=b[-1]['immediate']))
        for actor,seq in people.items():
            x=total(seq[sl])
            assert sum(x[k] for k in ('empty','mixed','bulk','other','still'))==hi-lo+1
            out['npc'].append(dict(**tag,actor=actor,**x))
        for edge,seq in road.items():
            x=total(seq[sl])
            x['end']=seq[sl][-1]['end']
            out['roads'].append(dict(**tag,edge=edge,**x))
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
    print(label,ratios(total(days)))


def ratios(x):
    return dict(x,fill=fill(x['wanted'],x['unmet']),net_pct=100*x['net']/x['wanted'],
                equipment=x['equipment_sum']/x['grain_sites'])


def compare(out):
    for table in ('comparison','economy'):
        grouped=defaultdict(dict)
        for row in out[table]:
            grouped[row.get('day',(row.get('lo'),row.get('hi')))][row['mode']]=row
        for group in grouped.values():
            for a,b in [('I1','I0'),('I2','I1'),('I2','I0')]:
                x,y=group[a],group[b]
                out['delta'].append(dict(pair=a+'-'+b,lo=x.get('lo',x.get('day')),
                    hi=x.get('hi',x.get('day')),**{k:x[k]-y[k] for k in x if k in y and
                    k not in ('mode','lo','hi','day') and x[k] is not None and y[k] is not None}))
    groups=defaultdict(dict)
    fixed={}
    for x in out['products']:
        if x['pid'] not in P:
            continue
        key=x['city'],x['pid']
        assert fixed.setdefault(key,x['band'])==x['band']
        groups[x['lo'],x['hi'],x['band']].setdefault(x['mode'],{})[key]=x
    for (lo,hi,band),modes in groups.items():
        common=set.intersection(*[{k for k,v in rows.items() if v['first']} for rows in modes.values()])
        for mode,rows in modes.items():
            for sample in ('all','common'):
                part=[v for k,v in rows.items() if v['first'] and (sample=='all' or k in common)]
                waits=[x['wait'] for x in part if x['wait']!=None]
                n=len(part)
                out['distance'].append(dict(mode=mode,lo=lo,hi=hi,band=band,sample=sample,
                    pairs=len(rows),demand=n,hit=len(waits),pct=100*len(waits)/n if n else None,
                    median_wait=median(waits) if waits else None,miss=n-len(waits),
                    resumed=sum(len(v['resume'].split()) for v in part),
                    longest=max((v['longest'] for v in part),default=None)))


def draw(rows):
    coords={c:(int(x)/8+30,int(y)/8+20) for c,x,y in re.findall(
        r'"(RE\d+)":\s*Vector2\((\d+),\s*(\d+)\)',Path('scripts/map_layer.gd').read_text())}
    assert set(coords)==set(C)
    svg=['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 980 1650" font-family="sans-serif">',
         '<rect width="980" height="1650" fill="#f6f8fa"/>',
         '<defs><marker id="a" markerWidth="6" markerHeight="6" refX="5" refY="3" orient="auto"><path d="M0 0L6 3L0 6Z" fill="#08786e"/></marker></defs>']
    for i,(label,(name,_)) in enumerate(MODES.items()):
        svg.append(f'<g transform="translate(0 {550*i})"><text x="24" y="32" font-size="22">{label} · {name}　木炭の最終着荷 120–179日</text>')
        svg.append('<text x="24" y="60" font-size="15">都市番号　発 / 通過 / 着（個）　緑は確認済経路のみ　橙は経路不明の着荷を含む</text>')
        traffic=Counter()
        unknown=set()
        counts=defaultdict(Counter)
        for x in rows:
            if x['mode']!=label:
                continue
            q=x['qty']
            counts[x['src']]['s']+=q
            counts[x['dest']]['a']+=q
            route=x['route'].split()
            if not route:
                unknown.add(x['dest'])
                continue
            assert (route[0],route[-1])==(x['src'],x['dest'])
            for c in route[1:-1]:
                counts[c]['t']+=q
            for a,b in zip(route,route[1:]):
                assert any({a,b}=={u,v} for u,v,_ in E.values())
                traffic[a,b]+=q
        assert sum(v['s'] for v in counts.values())==sum(v['a'] for v in counts.values())
        for c in C:
            close(counts[c]['a'],sum(r['qty'] for r in rows if r['mode']==label and r['dest']==c))
        for a,b,_ in E.values():
            x,y=coords[a]
            u,v=coords[b]
            svg.append(f'<path d="M{x} {y}L{u} {v}" stroke="#c1cbd2" stroke-width="2"/>')
        for (a,b),q in traffic.items():
            x,y=coords[a]
            u,v=coords[b]
            svg.append(f'<path d="M{x} {y}L{x+.73*(u-x)} {y+.73*(v-y)}" stroke="#08786e" stroke-width="3" marker-end="url(#a)"><title>{a} → {b} × {q}</title></path>')
        for c,(x,y) in coords.items():
            color='#bd5100' if c in unknown else '#203446'
            svg.append(f'<circle cx="{x}" cy="{y}" r="13" fill="{color}"/><text x="{x}" y="{y+4}" font-size="12" text-anchor="middle" fill="white">{c[-2:]}</text>')
            z=counts[c]
            if z:
                if c in ('RE0015','RE0004','RE0007','RE0003'):
                    x-=82
                svg.append(f'<text x="{x+16}" y="{y+4}" font-weight="bold" font-size="13" stroke="#f6f8fa" stroke-width="3" paint-order="stroke">{z["s"]}/{z["t"]}/{z["a"]}</text>')
        svg.append('</g>')
    Path(str(PREFIX)+'coal.svg').write_text('\n'.join(svg+['</svg>'])+'\n')


def main(folder):
    out=defaultdict(list)
    for label in MODES:
        with (folder/(label+'.jsonl')).open() as stream:
            h,*rows,end=map(json.loads,stream)
        assert end==dict(complete=True,day=179,rng=197902706)
        series(label,h,rows,out)
        for product in out['products']:
            if product['mode']==label and product['pid']==COAL and product['hi']-product['lo']==59:
                close(product['arr'],sum(x['qty'] for x in out['coal'] if x['mode']==label and x['dest']==product['city']))
    # Rejoin 20-day runs, including runs spanning both internal boundaries.
    for full in out['cities']:
        if full['hi']-full['lo']!=59:
            continue
        best=tail=0
        for x in out['cities']:
            if x['mode']==full['mode'] and x['city']==full['city'] and x['hi']-x['lo']==19:
                best=max(best,x['longest'],tail+x['left'])
                tail=x['right']+(tail if x['right']==20 else 0)
        assert (best,tail)==(full['longest'],full['right'])
    compare(out)
    draw(out['coal'])
    assert len(out['local'])==3*24*60
    for name,rows in out.items():
        save(name,rows)


if __name__=='__main__':
    main(Path(sys.argv[1]))
