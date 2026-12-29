"""Observed update days. Shipping clock and morning demand are deliberately separate."""
from gom_c02c_mr5b2e1a4a_bulk_network_roads import *
from gom_c02c_mr5b2e1b1_tool_supply_supply import holdings

groups={x['product_id']:(x['group_id'],float(x['fulfillment_per_unit'])) for x in master('household/demand_products')}
ports={x['city_id']:int(x['port_level']) for x in read('data/city_ports.csv')}
ware={x['city_id']:float(x['capacity'])/300 for x in read('data/warehouses.csv')}
services=defaultdict(Counter)
for c in C:
    scale=dict(port_level=ports.get(c,0),warehouse_cap_300=ware.get(c,0),road_degree=len(adj[c]))
    for x in master('service_requirements'):
        if x['product_id'] in P:
            services[c,x['product_id']][x['kind']]+=scale[x['scale_basis']]*float(x['qty_per_scale'])/int(x['period_days'])

def demands(r):
    fields=defaultdict(Counter)
    ind=r['detail']['industry']
    for site,x in ind['base'].items():
        for p,v in x['nominal_outputs'].items():
            fields[site[:6],p]['rated']+=v
    for site,x in ind['recipes'].items():
        fields[site[:6],x['product_id']]['rated']+=x['nominal']
        for p,v in x['inputs'].items():
            fields[site[:6],p].update(raw=v['nominal'],request=v['desired'],raw_gap=v['unmet'])
    for key in ['maintenance','supplements']:
        for site,x in ind[key].items():
            a=fields[site[:6],site.split(':')[-2]]
            a[key]+=x['nominal_daily']
            a['request']+=x['desired']
    for c in C:
        for p in P:
            a=fields[c,p]
            a.update(services[c,p])
            if p in groups:
                g,k=groups[p]
                a['hh']=sum(t['current']['products'].get(p,{}).get('wanted',0)/k
                            for t in r['detail']['classes'][c+':'+g].values())
            a['request']+=a['hh']+a['public']+a['business']
            a['need']=sum(a[k] for k in ('hh','raw','maintenance','supplements','business','public'))
    return fields

def gap(seq):
    first=arrive=None
    streak=longest=0
    resume=[]
    breaks=0
    last=False
    ever=False
    for d,need,q in seq:
        if need and first is None:
            first=d
        if first is not None and q and arrive is None:
            arrive=d
        if last and not need:
            breaks+=1
        if q and streak and need and ever:
            resume.append(str(d))
        if q:
            ever=True
        streak=streak+1 if need and not q else 0
        longest=max(longest,streak)
        last=need
    return dict(first=first,arrival=arrive,wait=None if arrive is None else arrive-first,
                longest=longest,resume=' '.join(resume),breaks=breaks,open_gap=streak)

def verify_move(seen,key,start,eta,day):
    assert key not in seen and start<eta==day
    seen.add(key)

def collect(h,rows,boards):
    items=defaultdict(list)
    events=[]
    seen=set()
    prev=h['initial']
    for r,(sd,orders,offers,roads_now,closed) in zip(rows,boards,strict=True):
        d=r['day']
        fields=demands(r)
        s=r['shipment']
        morning=r['morning']['book']
        for key,entry in morning.items():
            c,role,p,side=key.split('/')
            fields[c,p][side]+=entry[1]
        for j in r['receipts'].values():
            fields[j['city'],j['pid']]['reserved']+=j['remaining']
        def add(kind,j,stamp,src,dest,start,finish,via=''):
            p=j['pid']
            if p not in P:
                return
            q=j['quantity']
            if kind in ('direct','background','relay'):
                if finish<=d:
                    verify_move(seen,(kind,stamp),start,finish,d)
                    fields[dest,p][kind]+=q
            elif kind=='merchant':
                fields[dest,p]['merchant']+=q
            events.append(dict(day=d,mode=kind,id=stamp,pid=p,src=src,dest=dest,qty=q,depart=start,
                end=finish,via=via,purpose=j['purpose'],order=j.get('buy_id',j.get('id'))))
        for j in s['jobs']:
            fields[j['src'],j['pid']]['shipped']+=j['quantity']
            add('send',j,j['job_id'],j['src'],j['dest'],sd,j['eta'],j['route'])
        for j in r['received']['jobs']:
            add('background',j,j['job_id'],j['src'],j['dest'],j['departure_day'],j['eta'],j['route'])
        for a in r['arrivals']:
            t=a['trip']
            for j in t['jobs']:
                add('direct',j,j['job_id'],j['src'],j['dest'],j['departure_day'],j['eta'],t['fare']['edge'])
        for j in r['contracts'].values():
            if j.get('delivered')==d:
                add('relay',j,j['cargo_id'],j['src'],j['dest'],j['departed'],d,j['hub'])
        for e in r['npc']:
            if 'trip' in e:
                t=e['trip']
                for j in t['jobs']:
                    add('dispatch',j,j['job_id'],j['src'],j['dest'],d,j['eta'],t['fare']['edge'])
            if 'side' not in e:
                continue
            if e['side']=='buy':
                add('merchant',e,e['actor'],'',e['city'],None,d)
            else:
                add('pickup',e,e['actor'],e['city'],'',d,None)
        for o in orders.values():
            fields[o['city'],o['pid']]['pre_'+o['side']]+=o['open_qty']
        for p in P:
            sellers={c for c in C if fields[c,p]['pre_sell']}
            for c in C:
                a=fields[c,p]
                a['day']=d
                f=Counter(r['flows'][c].get(p,{}))
                a['made']=f['base_output']+f['processing_output']
                a['input']=f['processing_input']
                a['maint_used']=f['maintenance_used']
                a['other']=sum(v for k,v in f.items() if k.endswith('_used') and k!='maintenance_used')
                a['used']=a['input']+a['maint_used']+a['other']
                a['opening']=prev['stock'][c].get(p,[0])[-1]
                a['stock']=r['stock'][c].get(p,[0])[-1]
                a['arr']=sum(a[k] for k in ['background','direct','relay','merchant'])
                assert f['incoming']==0 and abs(f['correction'])<1e-8
                eq(f['opening']+a['made']-a['used'],f['closing'])
                usable(f['opening'],a['made'],a['used'])
                eq(f['closing']+a['arr'],a['stock']+sum(e['qty'] for e in events if e['day']==d and e['src']==c and e['pid']==p and e['mode']=='pickup')+
                   sum(j['quantity'] for e in r['npc'] if 'trip' in e for j in e['trip']['jobs'] if j['src']==c and j['pid']==p))
                near=sorted(adj[c][v] for v in sellers.intersection(adj[c]))
                available=[i for i in near if s['slots'].get(i)]
                a['near']=len(near)
                a['slots']=len(available)
                if not a['pre_buy']:
                    status='no_order'
                elif not sellers-{c}:
                    status='no_sell'
                elif not near:
                    status='remote'
                elif not available:
                    status='no_slot'
                elif any(j['dest']==c and j['pid']==p for j in s['jobs']):
                    status='chosen'
                elif all(not s['unused'][i] for i in available):
                    status='other_job'
                else:
                    status='unknown'
                a[status]=1
                a['status']=status
                items[c,p].append(a)
        prev=r
    return items,events

def check_dates(seq):
    assert [v['day'] for v in seq]==list(range(120,180))

def usable(before,made,use):
    assert use<=before+made+1e-7

def tests():
    assert gap([(139,1,1),(140,1,0),(141,1,0),(142,1,2)])['resume']=='142'
    assert gap([(139,1,0),(140,1,0),(141,0,0),(142,1,0)])['longest']==2
    seq=[dict(day=i) for i in range(120,180)]
    for fn,args in [(check_dates,[seq[:-1]]),(check_dates,[seq+[seq[-1]]]),
                    (verify_move,[set(),1,120,122,121]),(verify_move,[{1},1,120,122,122]),
                    (usable,[0,0,1])]:
        try:
            fn(*args)
        except AssertionError:
            continue
        raise AssertionError('negative fixture accepted')

def encode(values):
    from itertools import groupby
    out=[]
    for v,g in groupby(values):
        n=len(list(g))
        x=str(v)
        if isinstance(v,float):
            x=('%0.7f'%v).rstrip('0').rstrip('.')
        out.append(x+('*'+str(n) if n>1 else ''))
    return ' '.join(out)

def report(h,rows,items,events,out):
    daily=[]
    city=[]
    periods=[]
    balance=[]
    statuses='no_order no_sell remote no_slot other_job chosen unknown'.split()
    keys='rated hh raw maintenance supplements business public need made input maint_used other used raw_gap direct relay background merchant arr shipped'.split()
    for (c,p),seq in sorted(items.items()):
        check_dates(seq)
        def trend(k):
            return encode(a[k] for a in seq)
        daily.append(dict(city=c,pid=p,**{k:trend(k) for k in
            'buy sell pre_buy pre_sell near slots status arr used stock made reserved request'.split()}))
        parts=[]
        for l,t in windows:
            sub=seq[l-120:t-119]
            a={k:sum(x[k] for x in sub) for k in keys+statuses}
            assert sum(a[k] for k in statuses)==len(sub)
            g=gap([(x['day'],x['buy'],x['arr']) for x in sub])
            if t-l==59:
                for k in a:
                    eq(a[k],sum(z[k] for z in parts))
                prior=sum(v[1] for key,v in h['initial']['book'].items() if key.startswith(c+'/') and key.endswith('/'+p+'/buy'))
                city.append(dict(city=c,pid=p,initial_buy=prior,opening=seq[0]['opening'],closing=sub[-1]['stock'],
                    reserved=sub[-1]['reserved'],last_sell=sub[-1]['sell'],net=a['rated']-a['need'],
                    no_request=sum(x['request']<1e-9 for x in seq),
                    local_cover=sum(x['request']>1e-9 and x['made']>=x['request'] for x in seq),
                    **a,**g))
            else:
                parts.append(a)
                periods.append(dict(city=c,pid=p,lo=l,hi=t,made=a['made'],used=a['used'],buy_days=len(sub)-a['no_order'],
                    **{k:a[k] for k in ['background','direct','relay','merchant']},end=sub[-1]['stock'],**g))
    state={r['day']:r for r in [h['initial']]+rows}
    for l,t in windows:
        for p in P:
            sub=[x for c in C for x in items[c,p][l-120:t-119]]
            made=sum(x['made'] for x in sub)
            used=sum(x['used'] for x in sub)
            before=sum(holdings(state[l-1],p))
            town,npc,store,road=holdings(state[t],p)
            eq(before+made-used,town+npc+store+road)
            eq(store+road,sum(items[c,p][t-120]['reserved'] for c in C))
            balance.append(dict(pid=p,lo=l,hi=t,initial=before,made=made,used=used,town=town,npc=npc,store=store,road=road))
    write(out,'balance',balance)
    write(out,'cities',city)
    write(out,'windows',periods)
    write(out,'events',events)
    for p in P:
        write(out,'days'+p,[x for x in daily if x['pid']==p])
    print('flows PASS',len(city),len(events))

if __name__=='__main__':
    tests()
    h,r,b=data(sys.argv[1])
    report(h,r,*collect(h,r,b),sys.argv[2])
