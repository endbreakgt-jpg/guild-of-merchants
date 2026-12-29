"""Pure, single-opportunity price screens on detached observations."""
from gom_c02c_mr5b2e1a4a_bulk_network_roads import *
from functools import lru_cache
from heapq import heappop,heappush
S={x['product_id']:int(x['carry_size']) for x in master('products') if x['carry_size']}
depots={x['city_id']:float(x['rate']) for x in read('data/warehouses.csv')}
FRESH={x['product_id'] for x in master('products') if x['decay_review']=='H'}
ALL=frozenset(range(1,7))
V=[frozenset()]+[frozenset([i]) for i in range(1,7)]+[ALL]
A,B,Y,Z='RE0001 RE0014 RE0015 RE0016'.split()
IRON=Z+'/industry:'+Z+':IRON/PR053/buy'

def duration(a,b):
    return E[adj[a][b]][2]

def reward(q,size,t):
    return 3+.25*q*size*t

def direct(n,size,t,ask,bid,buyer,seller,br,sr):
    for q in range(n,0,-1):
        g=q*ask
        pay=reward(q,size,t)
        if g>min(q*bid,buyer):
            continue
        buy=g+pay<=min(q*bid,buyer)
        sell=g>pay and pay<=seller
        if buy or sell:
            return q,pay,not buy or (sell and (seller-pay)/sr>(buyer-g-pay)/br)
    return 0,0,False

def relay_price(q,size,ask,bid,ts,rate):
    rewards=[reward(q,size,t) for t in ts]
    storage=q*size*rate*5
    fees=sum(rewards)+storage
    return rewards,storage,fees,q*ask+fees<=q*bid,q*ask>fees and ask<=bid

def margin(q,ask,bid,tax,fare,back):
    return q*(bid*(1-tax)-ask)-fare-back

def pathlist(a,b,limit=5,prior=()):
    if a==b:
        yield prior+(a,)
    elif limit:
        for c in sorted(adj[a]):
            if c not in prior:
                yield from pathlist(c,b,limit-1,prior+(a,))

@lru_cache(None)
def via(a,b):
    return [(p,i) for p in pathlist(a,b) for i in range(1,len(p)-1) if p[i] in depots]

def volume(q,n):
    return q*n

class Estimate:
    def __init__(self,areas,geo):
        self.areas=areas
        self.geo=geo

    def fare(self,id,path,n):
        return sum(self.geo[id][a+b][0]+n*self.geo[id][a+b][1] for a,b in zip(path,path[1:]))

    def allowed(self,id,path,wide):
        return wide or all(self.geo[id][a+b][3] for a,b in zip(path,path[1:]))

    @lru_cache(None)
    def move(self,id,src,hub,wide):
        queue=[(0,(src,))]
        seen=set()
        while queue:
            t,p=heappop(queue)
            c=p[-1]
            if c in seen:
                continue
            if c==hub:
                return t,self.fare(id,p,0),p
            seen.add(c)
            for nxt in adj[c]:
                if nxt not in seen and self.allowed(id,[c,nxt],wide):
                    heappush(queue,(t+duration(c,nxt),p+(nxt,)))
        return 999,0,()

    def price(self,snap,id,src,key,flags,only=0):
        day,focus,book,actors,space,_=snap
        dst,role,p,_=key.split('/')
        sk=src+'/free/'+p+'/sell'
        sell,buy=book.get(sk),book.get(key)
        a=actors[id]
        cap=a[2]*(1+int(4 in flags))-a[3]
        pos=src if 2 in flags else a[0]
        carrier=id in self.areas
        near=dst in adj[src]
        busy=a[4] or a[5]
        reasons=set()
        wide=5 in flags
        if not sell or not buy:
            return None,{'absent'}
        if busy and 3 not in flags:
            reasons.add('busy')
        if pos!=src:
            reasons.add('position')
        if not near and (not carrier or not via(src,dst)):
            reasons.add('route')
        if near and not self.allowed(id,[src,dst],wide):
            reasons.add('area')
        size=S[p]
        n=min(sell[1],sell[5],buy[1],cap//size)
        if only:
            n=min(n,only)
        if n<1:
            reasons.add('capacity' if cap<size else 'stock')
        ask,bid=sell[2],buy[2]
        if not sell[7]:
            reasons.add('stock')
        if buy[4]<ask:
            reasons.add('funds')
        if 1 not in flags:
            for c,k,row in [(src,sk,sell),(dst,key,buy)]:
                note=a[7][c]
                seen=note['rows'].get(k)
                if not seen or (not near and note['source'] not in ('visit','weekly') and c==dst):
                    reasons.add('info')
                    continue
                if row[0]!=seen['id'] or (c==src and seen['price']!=ask) or (not near and c==dst and seen['price']>bid):
                    reasons.add('stale')
                if not near and c==dst and not seen['registered']:
                    reasons.add('unregistered')
                if c==dst:
                    bid=min(bid,seen['price'])
                n=min(n,seen['qty'])
        if carrier and bid<ask:
            reasons.add('price')
        if reasons:
            return None,reasons
        if near:
            t=duration(src,dst)
            if carrier:
                q,r,s=direct(n,size,t,ask,bid,buy[4],sell[4],rank[dst],rank[src])
                if not q:
                    return None,{'terms' if not direct(n,size,t,ask,bid,1e20,1e20,1,1)[0] else 'funds'}
                cost=self.fare(id,[src,dst],a[3]+q*size)
                if cost>a[1]:
                    return None,{'cash'}
                net=r-cost
                if net<0 and 6 not in flags:
                    return None,{'loss'}
                return (q,t,net,cost,'',src+' '+dst,r,s),set()
            tax=self.geo[id][src+dst][2]
            back=self.fare(id,[dst,src],0)
            for q in range(n,0,-1):
                cost=self.fare(id,[src,dst],a[3]+q*size)
                if ask*q+cost+back>a[1] or buy[4]<buy[2]*q:
                    continue
                net=margin(q,ask,bid,tax,cost,back)
                if net<=0 and 6 not in flags:
                    return None,{'loss'}
                return (q,t,net,cost+back,'',src+' '+dst,0,False),set()
            return None,{'funds'}
        if a[5] or a[8] or a[3]:
            return None,{'contract'}
        choices=[]
        for path,i in via(src,dst):
            hub=path[i]
            left,right=path[:i+1],path[i:]
            if not self.allowed(id,left,wide):
                reasons.add('area')
                continue
            t,u=[sum(duration(x,y) for x,y in zip(part,part[1:])) for part in (left,right)]
            for other in self.areas:
                if other==id:
                    continue
                b=actors[other]
                if not b[6] and (3 not in flags or b[5] or b[8] or b[3] or b[10]):
                    reasons.add('peer')
                    continue
                if not self.allowed(other,right,wide):
                    reasons.add('peer_area')
                    continue
                rd,empty,route=self.move(other,b[0],hub,wide)
                if rd>t+5:
                    reasons.add('late')
                    continue
                top=min(n,space[hub]//size,b[2]*(1+int(4 in flags))//size)
                if not top:
                    reasons.add('warehouse')
                for q in range(top,0,-1):
                    rewards,storage,total,pay_b,pay_s=relay_price(q,size,ask,bid,[t,u],depots[hub])
                    if not (pay_b or pay_s):
                        reasons.add('terms')
                        continue
                    paid=pay_b and buy[4]>=ask*q+total
                    if buy[4]<ask*q or (not paid and not (pay_s and sell[4]>=total)):
                        reasons.add('funds')
                        continue
                    costs=[self.fare(id,left,q*size),self.fare(other,right,q*size)+empty]
                    if costs[0]>a[1] or costs[1]>b[1]:
                        reasons.add('cash')
                        continue
                    if any(r<c for r,c in zip(rewards,costs)) and 6 not in flags:
                        reasons.add('loss')
                        continue
                    choices.append((q,max(t,rd)+u,sum(rewards)-sum(costs),sum(costs),other,' '.join(path),total,not paid))
                    break
        if not choices:
            return None,reasons or {'peer'}
        return max(choices,key=lambda x:(x[0]/x[1],x[2])),set()

def pack(candidates):
    """One snapshot. Conservative: do not split a physical stock, order or payer account."""
    taken=set()
    kept=[]
    for k,tokens in candidates:
        if taken.isdisjoint(tokens):
            taken.update(tokens)
            kept.append(k)
    return kept
