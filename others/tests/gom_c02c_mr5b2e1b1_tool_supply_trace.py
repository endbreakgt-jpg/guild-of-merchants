from gom_c02c_mr5b2e1b1_tool_supply_supply import *
from collections import defaultdict


def trace(state,obs,out):
    rows=list(map(json.loads,obs.open()))
    books=unique([(d,x) for t,d,x in rows if t=='book'],lambda z:z[0])
    alloc=unique([(d,x) for t,d,x in rows if t=='allocation'],lambda z:z[0])
    fc=unique([(d,x) for t,d,x in rows if t=='forecast'],lambda z:(z[0],z[1][0]['purpose'],z[1][0]['city']))
    assert sorted(books)==list(range(119,180)) and sorted(alloc)==list(range(120,180))
    assert len(fc)==61*150
    grain=sorted(set(site for site,p in rates() if site.endswith('B_GRAIN')))
    cycles={}
    timeline=[]
    history=defaultdict(Counter)
    for d in range(120,180):
        r=state[d]
        book=books[d][1]
        bids={k:v for k,v in book.items() if k.endswith('/buy')}
        sells={k:v for k,v in book.items() if k.endswith('/sell')}
        assert not bids and len(sells)==1
        address,(sell,offer)=next(iter(sells.items()))
        assert address=='RE0016/free/PR057/sell'
        assert r['book'][address][:2]==[sell['id'],sell['open_qty']]
        assert not any(j['pid']==TOOL for j in r['receipts'].values())
        assert not any(j['pid']==TOOL for _,j in moves(r))
        assert not any(e.get('pid')==TOOL for e in r['npc'])
        for site in grain:
            c=site.split(':')[0]
            key=site+':PR057:maintenance'
            need,available,stock=alloc[d][1][key]
            claim=r['detail']['industry']['maintenance'][key]
            b=r['detail']['industry']['base'][site]
            eq(need,claim['desired'])
            eq(min(need,available),claim['used'])
            eq(b['equipment'],factor(.5,claim['fulfillment'],claim['cycle_started']))
            start=claim['next_due_day']-30 if claim['cycle_started'] else 0
            if start:
                assert start<=d<start+30
            if d>120:
                prev=state[d-1]['detail']['industry']['maintenance'][key]
                if start==d:
                    eq(claim['expired'],prev['remaining'])
                    eq(need,claim['cycle_required'])
                else:
                    eq(need,prev['remaining'])
                    eq(claim['expired'],0)
            assigned=stock.get('assigned',{})
            free=stock.get('free',0)
            other=sum(v[1] for k,v in alloc[d][1].items() if k.startswith(c+':') and k!=key)
            purpose='industry:'+site
            a,f,market,receipts,prior=fc[d,purpose,c][1]
            assert order(f,bool(prior))==a['open_qty']==0
            assert not prior and not receipts and f['arrivals']==0
            assert not any(k.endswith('/PR057/buy') for k in r['morning']['book'])
            new=claim['cycle_required'] if start==d else 0
            short=claim['unmet']>EPS
            conflict=exposure(available,other,need)
            row=dict(day=d,city=c,start=start,next_due=claim['next_due_day'],new=new,need=need,
                free=free,assigned=assigned.get(purpose,0),other_allowance=other,available=available,
                used=claim['used'],expired=claim['expired'],remain=claim['remaining'],factor=b['equipment'],
                short=int(short),competing=int(conflict),raw=f['raw'],trigger=int(f['trigger']),
                small=f['small_net'],reason=a['reason'],previous=prior.get('id'),firm=f['arrivals'],
                qty=a['open_qty'],sell_id=sell['id'],ask=offer['price'],units=sell['open_qty'],
                cash=r['funds']['private'][c])
            timeline.append(row)
            group=cycles.setdefault((c,start),dict(city=c,start=start,first=d,due=claim['next_due_day'],
                required=claim['cycle_required'],new=0,used=0,remaining=0,expired_next=None))
            group['new']+=new
            group['used']+=claim['used']
            group['remaining']=claim['remaining']
            if (c,d-30) in cycles:
                cycles[c,d-30]['expired_next']=claim['expired']
            for lo,hi in windows:
                if lo<=d<=hi:
                    for label in ('ALL',c):
                        v=history[lo,hi,label]
                        v.update(days=1,new=new,used=claim['used'],expired=claim['expired'],repeated=claim['unmet'],
                            short=int(short),competing=int(conflict),stock_zero=int(short and free+sum(assigned.values())<=EPS),
                            floor=int(b['equipment']<=.5+EPS),below=int(a['reason']=='below_integer_lot'),
                            wait=int(a['reason']=='await_reorder_point'),covered=int(a['reason']=='local_coverage'),
                            overlap=int(short and a['reason']=='below_integer_lot'),orders=a['open_qty'],
                            seller=int(c!=sell['city']),ask_only=int(c!=sell['city'] and row['cash']>=offer['price']))
                        v['max_raw']=max(v['max_raw'],f['raw'])
                        if f['small_net'] is not None:
                            v['max_small']=max(v.get('max_small',0),f['small_net'])
    assert len(timeline)==660
    headers='days new used expired repeated short competing stock_zero floor below wait covered overlap orders seller ask_only max_raw max_small'.split()
    summary=[]
    for (lo,hi,c),v in sorted(history.items()):
        assert v['days']==v['below']+v['wait']+v['covered']
        summary.append(dict(lo=lo,hi=hi,city=c,**{k:v.get(k) for k in headers}))
    end=history[160,179,'ALL']
    assert end['days']==220 and end['floor']==200
    eq(end['used'],0)
    write(out,'cycles',list(cycles.values()))
    write(out,'tools',summary)
    write(out,'timeline',timeline)
    print('allocation, order, cycle PASS')


if __name__=='__main__':
    assert __debug__
    old,new,out=Path(sys.argv[1]),Path(sys.argv[2]),sys.argv[3]
    compare(old,new,60)
    check(new,60,'reposition_v1')
    trace(load(old),Path(str(new)+'.obs'),out)
