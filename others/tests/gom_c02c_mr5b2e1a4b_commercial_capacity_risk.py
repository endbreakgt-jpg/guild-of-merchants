from gom_c02c_mr5b2e1a4b_commercial_capacity_coal import *

focus={'PR024','PR083','PR006'}
def risk(e,before,rows,out,bulk):
    dep=defaultdict(Counter)
    serial=set()
    orders=[]
    details=[]
    picks=[]
    sizes=Counter()
    slots=read(Path(__file__).with_name('gom_c02c_mr5b2e1a4a_bulk_network_slots.csv'))
    posted=Counter()
    for x in slots:
        for s in x['cargo'].split():
            src,p,n=s.split('/')
            posted[int(x['day']),x['road'],src,p]+=int(n)
    for r in rows:
        d=r['day']-1
        jobs=r['shipment']['jobs']
        pool=[]
        for j in jobs:
            src,dst,p,key,n=j['src'],j['dest'],j['pid'],j['buy'],j['quantity']
            assert j['job_id'] not in serial and d==j['departure_day']
            serial.add(j['job_id'])
            posted[d,j['route'],src,p]-=n
            sizes[p]+=n
            dep[p,dst,j['purpose']].update(sent=n,jobs=1)
            if p not in focus:
                continue
            snap=before[d]
            book=snap[2]
            b,s=book[key],book[j['sell']]
            assert b[0]==j['buy_id'] and s[0]==j['sell_id'] and s[5]>=n and b[4]>=s[2]*n
            plausible=[]
            for id,a in snap[3].items():
                if id=='YOU':
                    continue
                estimate,why=e.price(snap,id,src,key,V[0],n)
                eligible=e.geo[id][src+dst][3]
                here=a[0]==src
                cost=e.fare(id,[src,dst],n*S[p]+a[3])
                cap=a[2]-a[3]>=n*S[p]
                blocked=a[4] or a[5]
                role='carrier' if id in e.areas else 'profit'
                if role=='carrier':
                    q,reward_amt,_=direct(n,S[p],duration(src,dst),s[2],b[2],b[4],s[4],rank[dst],rank[src])
                    value=None
                    if q==n:
                        value=reward_amt-cost
                else:
                    cost+=e.fare(id,[dst,src],0)
                    value=margin(n,s[2],b[2],e.geo[id][src+dst][2],cost,0)
                if estimate:
                    plausible.append(id)
                    tokens={('stock',src,p),('order',b[0]),('actor',id),('payer',tuple(b[6])),('source',tuple(s[6])),('slot',j['job_id'])}
                    pool.append(((j['job_id'],id),tokens))
                details.append(dict(day=d,job=j['job_id'],actor=id,role=role,city=a[0],here=int(here),blocked=int(blocked),
                    allowed=int(eligible),fits=int(cap),cash=a[1],fare=cost,isolated_net=value,
                    screen=int(bool(estimate)),why=' '.join(sorted(why)),active_turn=0))
            orders.append(dict(day=d,job=j['job_id'],pid=p,src=src,dest=dst,purpose=j['purpose'],qty=n,
                sell=s[0],buy=b[0],ask=s[2],bid=b[2],buyer=b[4],seller=s[4],limit=s[5],
                candidates=' '.join(plausible),executable=0))
        picks.extend(pack(pool))
        for j in r['received']['jobs']:
            dep[j['pid'],j['dest'],j['purpose']]['bg']+=j['quantity']
        for x in r['arrivals']:
            for j in x['trip']['jobs']:
                dep[j['pid'],j['dest'],j['purpose']]['direct']+=j['quantity']
        for j in r['contracts'].values():
            if j.get('delivered')==r['day']:
                dep[j['pid'],j['dest'],j['purpose']]['relay']+=j['quantity']
        for x in r['npc']:
            if x.get('side')=='buy':
                dep[x['pid'],x['city'],x['purpose']]['profit']+=x['quantity']
    assert not any(posted.values()) and sum(sizes.values())==139 and len(sizes)==27
    assert sum(int(x['unused']) for x in slots)==36 and sum(int(x['slots']) for x in slots)==175
    assert len(orders)==27 and len(details)==243 and [sizes[p] for p in ['PR024','PR083','PR006']]==[13,8,6]
    for x in orders:
        x['packed']=' '.join(i for j,i in picks if x['job']==j)
    table=[]
    for (p,c,role),v in sorted(dep.items()):
        if not v['sent']:
            continue
        total=sum(v[k] for k in ['bg','direct','profit','relay'])
        made=zero=dry=gap=0
        for r in rows:
            f=Counter(r['flows'][c].get(p,{}))
            made+=f['base_output']+f['processing_output']
            zero+=int(r['stock'][c].get(p,[0])[-1]<1e-8)
            count=sum(j['quantity'] for x in r['arrivals'] for j in x['trip']['jobs'] if j['buy']==c+'/'+role+'/'+p+'/buy')
            count+=sum(j['quantity'] for j in r['received']['jobs'] if j['buy']==c+'/'+role+'/'+p+'/buy')
            count+=sum(j['quantity'] for j in r['contracts'].values() if j.get('delivered')==r['day'] and j['buy']==c+'/'+role+'/'+p+'/buy')
            count+=sum(j['quantity'] for j in r['npc'] if j.get('key')==c+'/'+role+'/'+p+'/buy')
            dry=(dry+1)*int(count==0)
            gap=max(gap,dry)
        ratio=None
        if total:
            ratio=v['bg']/total
        table.append(dict(pid=p,city=c,purpose=role,**{k:v[k] for k in ['sent','jobs','bg','direct','relay','profit']},
            share=ratio,local=made,stockout=zero,gap=gap))
    catalog={x['product_id']:x for x in master('products')}
    review=[]
    for p,n in sorted(sizes.items()):
        sub=[x for x in table if x['pid']==p]
        review.append(dict(pid=p,name=catalog[p]['name'],bulk=int(p in bulk),slots=n,size=n*S[p],
            **{k:sum(x[k] for x in sub) for k in ['jobs','bg','direct','relay','profit']},
            only_bg=sum(x['share']==1 for x in sub),places=len(sub),
            exposed=sum(x['share']==1 and x['local']==0 and x['stockout']>0 for x in sub)))
    if set(P)==set(bulk):
        for flag,n,q in [(1,67,354),(0,72,214)]:
            assert [sum(x[k] for x in review if x['bulk']==flag) for k in ['slots','size']]==[n,q]
    for name,v in [('routes',table),('risk',review),('focus',orders),('alternatives',details)]:
        write(out,name,v)
    print('background',len(serial),len(orders),len(picks))
