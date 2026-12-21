from gom_c02c_mr5b2e1a4b_commercial_capacity_load import *
from gom_c02c_mr5b2e1a4a_bulk_network_static import paths

def views(file,h,limit=179):
    records=list(map(json.loads,file.open()))
    e=Estimate(h['areas'],next(x[-1] for x in records if x[-1]))
    turns=unique([x for x in records if x[1] and x[0]<=limit],lambda x:(x[0],x[1]))
    before=unique([x for x in records if not x[1]],lambda x:x[0])
    assert len(turns)==(limit-119)*9
    return e,turns,before

def coal(e,turns,rows,out):
    base=defaultdict(Counter)
    visits=defaultdict(set)
    examples=[]
    combo=[]
    player=[]
    truth=[]
    found=set()
    routes=paths(C,E)
    for (d,id),snap in sorted(turns.items()):
        _,_,book,actors,_,_=snap
        r=rows[d-120]
        decision,=[x for x in r['decisions'] if x['actor']==id]
        a=actors[id]
        role='carrier' if id in e.areas else 'profit'
        for src in [B,A]:
            sk=src+'/free/PR053/sell'
            if not (sk in book and IRON in book):
                continue
            sale,bid=book[sk],book[IRON]
            keys=[IRON]
            if src==B:
                keys+=sorted(k for k in book if k.startswith(Y+'/') and k.endswith('/PR053/buy'))
            if id=='NPC01':
                you=actors['YOU']
                note=you[7][Z]
                path=routes[src,Z][0][2]
                tax=e.geo['YOU'][path[-2]+Z][2]
                n=min(bid[1],sale[1],sale[5],(you[2]-you[3])//5,int(bid[4]/bid[2]))
                cost=e.fare('YOU',path,n*5)
                player.append(dict(day=d,src=src,actual=you[0],known=int(IRON in note.get('rows',{})),
                    qty=n,days=routes[src,Z][0][0],cost=cost,afford=int(n*sale[2]+cost<=you[1]),
                    net=margin(n,sale[2],bid[2],tax,cost,0),path=' '.join(path)))
            for key in keys:
                target=key[:6]
                seen=key in a[7][target]['rows']
                plan=decision.get('plan',{})
                selected=any(j.get('buy',j.get('target'))==key for j in plan.get('cart',[]))
                actual=any(j.get('buy')==key for x in r['npc'] if x['actor']==id for j in x.get('trip',{}).get('jobs',[]))
                q0=[]
                for v,flags in enumerate(V):
                    quote,reasons=e.price(snap,id,src,key,flags)
                    q0.append(quote)
                    index=(src,target,role,v)
                    stat=base[index]
                    stat['cases']+=1
                    stat.update(reasons)
                    if quote:
                        visits[index].add(d)
                        stat['passed']+=1
                        stat['quantity']+=quote[0]
                        stat['net']+=quote[2]
                        stat['days']+=quote[1]
                        stat['deficit']+=max(0,-quote[2])
                    if (d in [126,130,134,155,172] and id in ['NPC05','NPC06'] and key==IRON) or (v==0 and quote) or (key==IRON and v!=7 and quote):
                        examples.append(dict(day=d,id=id,src=src,buy=key,bid=book[key][0],sid=sale[0],
                            open_qty=book[key][1],city=a[0],seen=int(seen),v=v,reasons=' '.join(sorted(reasons)),
                            q=quote and quote[0],days=quote and quote[1],net=quote and quote[2],cost=quote and quote[3],
                            peer=quote and quote[4],path=quote and quote[5],decision=decision['reason'],
                            selected=int(selected),direct_departed=int(actual)))
                if not any(q0[:7]) and q0[7] and (id,src,target) not in found:
                    found.add((id,src,target))
                    for k in range(1,7):
                        val,why=e.price(snap,id,src,key,ALL-{k})
                        combo.append(dict(day=d,id=id,src=src,buy=key,remove=k,ok=int(bool(val)),reason=' '.join(sorted(why))))
                if key==IRON and src==B:
                    truth.append(dict(day=d,id=id,status=decision['reason'],city=a[0],buy=book[key][0],qty=book[key][1],
                        recognized=int(seen),selected=int(selected),relay_attempts=decision.get('relay',{}).get('attempts',0),
                        sold=sum(x['quantity'] for x in r['npc'] if x.get('key')==key and x['actor']==id),
                        rejected=' '.join(str(x[1]) for x in decision['rejected'] if x[0]==key)))
    stats=[]
    for idx,v in sorted(base.items()):
        src,dst,role,n=idx
        stats.append(dict(src=src,dst=dst,role=role,v=n,cases=v['cases'],passed=v['passed'],dates=len(visits[idx]),
            **{k:v[k] for k in 'quantity days net deficit route area info stale unregistered position busy contract peer peer_area late price stock capacity warehouse terms cash funds loss'.split()}))
    for name,table in [('scenarios',stats),('examples',examples),('player',player),('turns',truth),('restore',combo)]:
        if table:
            write(out,name,table)
    print('coal',len(truth),len(combo),len(examples))

if __name__=='__main__':
    h,rows=original(Path(sys.argv[1]))
    e,turns,bg=views(Path(sys.argv[2]),h,int(sys.argv[4]))
    coal(e,turns,rows,sys.argv[3])
