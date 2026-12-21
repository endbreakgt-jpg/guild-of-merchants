from gom_c02c_mr5b2e1a4b_commercial_capacity_quotes import *
import hashlib

def split(cargo,bulk):
    w=sum(S[p]*n for p,n in cargo.items() if p in bulk)
    other=sum(S[p]*n for p,n in cargo.items() if p not in bulk)
    group='empty'
    if w:
        group='bulk'
    if other:
        group='mixed' if w else 'other'
    return group,w,other

def original(file):
    for suffix,digest in [('', 'd14ba21c4541acd1a9800e3000b08e4f8f4acd32fe30574ee97626b0f5c0d9c2'),
                          ('.board','fd6d72eac285d98d73d897a9953ac0f4d14775a3bcebaa852e90e614d2b6214a'),
                          ('.obs','4e4338c69ab50605fcf1b3832d51e45cfee0b4aade2ace7233a7d2372e803a20')]:
        assert hashlib.file_digest(Path(str(file)+suffix).open('rb'),'sha256').hexdigest()==digest
    h,*rows,end=map(json.loads,file.open())
    assert end==dict(day=179,complete=True,rng=197902706)
    assert [r['day'] for r in [h['initial']]+rows]==list(range(119,180))
    return h,rows

def actual(h,rows,out,bulk):
    dayrows=[]
    ledger=defaultdict(Counter)
    history=defaultdict(dict)
    start={a['id']:a['cash'] for a in h['initial']['fleet']}
    prior={}
    sales=[]
    fifo=[]
    def post(mode,p,k,n):
        ledger[mode,p][k]+=n
    for r in rows:
        d=r['day']
        decisions={x['actor']:x for x in r['decisions']}
        received=defaultdict(Counter)
        for e in r['arrivals']:
            for j in e['trip']['jobs']:
                received[e['actor']][j['pid']]+=j['quantity']
                post('direct',j['pid'],'delivered',j['quantity'])
        relay={}
        for j in r['contracts'].values():
            if j.get('delivered')==d:
                post('relay',j['pid'],'delivered',j['quantity'])
                received[j['jobs'][1]['actor']][j['pid']]+=j['quantity']
            for task in j['jobs']:
                if not task['done']:
                    relay[task['actor']]=j
        for e in r['npc']:
            if e.get('side')=='buy':
                p=e['pid']
                received[e['actor']][p]+=e['quantity']
                post('profit',p,'delivered',e['quantity'])
                if p=='PR053':
                    eq(sum(x['quantity'] for x in e['fifo']),e['quantity'])
                    fifo.append(dict(day=d,id=e['actor'],city=e['city'],purpose=e['purpose'],order=e['id'],
                        qty=e['quantity'],gross=e['gross'],tax=e['tax'],lots=' '.join(str(x['day'])+'/'+x['city']+'/'+str(x['quantity']) for x in e['fifo']),
                        margin=e['gross']-e['tax']-sum(x['cost']*x['quantity'] for x in e['fifo'])))
        for a in r['fleet']:
            id=a['id']
            mode='profit' if id not in h['areas'] else 'direct'
            action=decisions[id]
            cargo=Counter()
            cost=0
            why=action['reason']
            if a['enroute']:
                assert d<a['arrival_day']
                if mode=='profit':
                    cargo.update(a['cargo'])
                elif 'carrier_job' in a:
                    trip=a['carrier_job']
                    for j in trip['jobs']:
                        cargo[j['pid']]+=j['quantity']
                    eq(sum(S[k]*v for k,v in cargo.items()),trip['load_used'])
                else:
                    mode='relay'
                    j=relay[id]
                    if j['holder']==id:
                        cargo[j['pid']]=j['quantity']
                        eq(j['load'],S[j['pid']]*j['quantity'])
                group,w,o=split(cargo,bulk)
                assert w+o<=a['cap']
                depart=prior.get(id,0)<=d
                if depart:
                    prior[id]=a['arrival_day']
                else:
                    assert prior[id]==a['arrival_day']
                for p,n in cargo.items():
                    if depart:
                        post(mode,p,'qty',n)
                        post(mode,p,'trips',1)
                    post(mode,p,'size_days',n*S[p])
                    if d==179:
                        post(mode,p,'end',n)
                if id=='NPC06' and 127<=d<134 and depart:
                    e,=[x for x in r['npc'] if x['actor']==id and 'edge' in x]
                    cost=e['total']
                    eq(w+o,e['used'])
                    sales.append(dict(day=d,src=a['city'],dst=a['dest'],fare=cost,coal=cargo['PR053'],
                        used=w+o,allocated=cost*cargo['PR053']*5/(w+o)))
            else:
                group='still'
                w=o=0
                depart=False
            dayrows.append(dict(day=d,id=id,mode=mode,state=group,start=int(depart),bulk=w,other=o,
                src=a['city'],dst=a['dest'],action=why,cash=a['cash'],delivered=sum(received[id].values())))
            history[id][d]=dayrows[-1]
        for j in r['shipment']['jobs']:
            p=j['pid']
            post('background',p,'qty',j['quantity'])
            post('background',p,'trips',1)
            post('background',p,'size_days',S[p]*j['quantity']*(min(j['eta'],180)-max(120,j['departure_day'])))
            if j['eta']>179:
                post('background',p,'end',j['quantity'])
        for j in r['received']['jobs']:
            post('background',j['pid'],'delivered',j['quantity'])
    individuals=[]
    for id,days in sorted(history.items()):
        assert len(days)==60
        for lo,hi in windows:
            a=[days[d] for d in range(lo,hi+1)]
            g=Counter(x['state'] for x in a)
            assert sum(g.values())==hi-lo+1
            initial=start[id] if lo==120 else days[lo-1]['cash']
            individuals.append(dict(id=id,role='carrier' if id in h['areas'] else 'profit',lo=lo,hi=hi,
                **{k:g[k] for k in ['bulk','other','mixed','empty','still']},trips=sum(x['start'] for x in a),
                bulk_size_days=sum(x['bulk'] for x in a),mixed_bulk=sum(x['bulk'] for x in a if x['state']=='mixed'),
                other_size_days=sum(x['other'] for x in a),delivered=sum(x['delivered'] for x in a),
                wait=sum(x['action']=='wait' for x in a),initial=initial,end=a[-1]['cash'],change=a[-1]['cash']-initial,
                decisions=' '.join(k+'/'+str(v) for k,v in sorted(Counter(x['action'] for x in a).items()))))
    assert len(dayrows)==540 and len(h['areas'])==6
    for role,n in [('carrier',360),('profit',180)]:
        assert sum(x['id'] in h['areas'] for x in dayrows)==360
        assert sum(sum(x[k] for k in ['bulk','other','mixed','empty','still']) for x in individuals if x['lo']==120 and x['hi']==179 and x['role']==role)==n
    assert sum(x['bulk']+x['other'] for x in dayrows)==sum(x['size_days'] for (m,p),x in ledger.items() if m!='background')
    assert sum(x['qty'] for x in fifo if x['city']==Y)==1
    assert [x['day'] for x in fifo if x['city']==Z]==[134]*3
    for name,table in [('people',individuals),('movement',dayrows),('fifo',fifo),('cost',sales)]:
        write(out,name,table)
    write(out,'cargo',[dict(mode=m,pid=p,bulk=int(p in bulk),trips=v['trips'],qty=v['qty'],size_qty=v['qty']*S[p],
                            size_days=v['size_days'],delivered=v['delivered'],end=v['end']) for (m,p),v in sorted(ledger.items())])
    return ledger

if __name__=='__main__':
    actual(*original(Path(sys.argv[1])),sys.argv[2],P)
