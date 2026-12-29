"""Re-evaluate one destination with all products in the actor's detached report."""
from gom_c02c_mr5b2e1a4b_commercial_capacity_risk import *
import subprocess,tempfile

def carts(e,turns,before,rows,out,engine,root):
    def cases():
        for (d,id),snap in turns.items():
            for k in snap[2]:
                if k.startswith(Y+'/') and k.endswith('/PR053/buy') and B+'/free/PR053/sell' in snap[2]:
                    yield snap,id,B,k,0
        for r in rows:
            for j in r['shipment']['jobs']:
                if j['pid'] in focus:
                    snap=before[j['departure_day']]
                    for id in snap[3]:
                        if id!='YOU':
                            yield snap,id,j['src'],j['buy'],j['job_id']
    refs=[]
    with tempfile.TemporaryDirectory() as tmp:
        f=Path(tmp)/'input'
        output=Path(tmp)/'plans'
        with f.open('w') as w:
            for snap,id,src,key,job in cases():
                d,_,book,actors,_,_=snap
                dst=key[:6]
                a=actors[id]
                if a[4] or a[5] or not e.allowed(id,[src,dst],False):
                    continue
                n=a[7][dst]
                s=a[7][src]
                fees=[e.fare(id,[src,dst],i) for i in range(a[2]+1)]
                t=duration(src,dst)
                empty=dict(days=0,total=0)
                mode='direct'
                if a[0]!=src:
                    if id not in e.areas or src not in adj[a[0]] or e.areas[id][src]>=3 or not e.allowed(id,[a[0],src],False):
                        continue
                    empty=dict(days=duration(a[0],src),total=e.fare(id,[a[0],src],0))
                    if not all(x['source'] in ('local','visit','weekly') and d+eta-x['observed']<14 for x,eta in [(s,empty['days']),(n,empty['days']+t)]):
                        continue
                    mode='position'
                note=dict(n,days=t,core=False,gap=0,fares=[dict(total=v,days=t) for v in fees])
                if id not in e.areas:
                    mode='profit'
                    note.update(fares=fees,back=e.fare(id,[dst,src],0),tax=e.geo[id][src+dst][2])
                payload=dict(local=s['rows'],neighbors={dst:note},cap=a[2],guard=True,outer=False,
                    cash=a[1]-empty['total'],used=a[3],cargo=a[8],sizes=S,fresh={p:p in FRESH for p in S})
                meta=dict(day=d,id=id,src=src,dst=dst,job=job,buy=key,mode=mode)
                w.write(json.dumps([meta,payload,empty])+'\n')
                refs.append(snap)
        script=Path(__file__).name.replace('.py','.gd')
        result=subprocess.run([engine,'--headless','--path',str(root),'--script','others/tests/'+script,'--',str(f),str(output)],capture_output=True,text=True,check=True,timeout=60)
        assert 'ERROR' not in result.stderr and 'cart PASS' in result.stdout,result.stderr[:500]
        table=[]
        for snap,(meta,plan) in zip(refs,map(json.loads,output.open()),strict=True):
            cart=plan.get('cart',[])
            qty=sum(j.get('quantity',j.get('count',0)) for j in cart if j.get('buy',j.get('target'))==meta['buy'])
            net=plan.get('net')
            if meta['mode']=='direct' and cart:
                cost=e.fare(meta['id'],[meta['src'],meta['dst']],sum(j['size']*j['quantity'] for j in cart))
                net=sum(reward(j['quantity'],j['size'],duration(meta['src'],meta['dst'])) for j in cart)-cost
            if meta['mode']=='profit':
                net=plan['score']*2*duration(meta['src'],meta['dst'])
            table.append(dict(**meta,lines=len(cart),qty=qty,net=net,positive=int(bool(qty and net>=0))))
        write(out,'cart',table)
