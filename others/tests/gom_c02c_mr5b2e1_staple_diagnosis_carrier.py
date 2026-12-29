"""Single-load full-information screen only. Pairs share supply and cannot be summed as volumes."""
from gom_c02c_mr5b2e1_staple_diagnosis_price import M, price
from gom_c02c_mr5b2e1_staple_diagnosis_supply import load, save, roads, Counter, K
from gom_c02c_mr5b2a_relay_foundation_check import sizes, ranks, COSTS

def terms(n,size,days,ask,bid,buyer,seller,br,sr):
    for q in range(n,0,-1):
        g=ask*q
        reward=3+.25*q*size*days
        if g>min(buyer,bid*q):
            continue
        buy=g+reward<=min(buyer,bid*q)
        sell=g>reward and reward<=seller
        if not (buy or sell):
            continue
        if buy and sell and (seller-reward)/max(1,sr)>(buyer-g-reward)/max(1,br):
            buy=False
        return q,reward,'buy' if buy else 'sell'
    return 0,0,None

def screen():
    h,rows=load()
    counts=[Counter() for m in M]
    for r in rows:
        cash=r['funds']['private']
        for key,v in r['staple'].items():
            dst,use,p,side=key.split('/')
            if use!='household' or side!='buy':
                continue
            for edge in roads:
                if dst not in (edge['from'],edge['to']):
                    continue
                src=edge['from'] if dst==edge['to'] else edge['to']
                ask=r['book'].get(src+'/free/'+p+'/sell')
                if not ask:
                    continue
                carriers=[a for a in r['fleet'] if a['id'] in h['areas'] and
                    max(h['areas'][a['id']].get(x,99) for x in (src,dst))<=3 and
                    min(h['areas'][a['id']][x] for x in (src,dst))<3]
                if not carriers:
                    continue
                size=sizes[p]
                n=min(ask[1],r['book'][key][1],max(a['cap'] for a in carriers)//size)
                for i,m in enumerate(M):
                    a=counts[i]
                    a['pairs']+=1
                    q,reward,origin=terms(n,size,edge['days'],ask[2],price(v,m),cash[dst],cash[src],ranks[dst],ranks[src])
                    fare=(2*edge['days']+.05*size*q)*COSTS['rank_multipliers'][ranks[dst]]+edge['toll']
                    ok=q>0 and reward>=fare
                    if i==0:
                        before,base=ok,q
                    a['terms']+=q>0
                    a['guard']+=ok
                    a['new']+=ok and not before
                    a['lost']+=before and not ok
                    a['shrunk']+=before and ok and q<base
                    a['present']+=ok and any(x['city']==src and not x['enroute'] and x['cash']>=fare and x['cap']>=q*size for x in carriers)
    cols='pairs terms guard new lost shrunk present'
    save('carrier','P '+cols,[(i,*(a[k] for k in cols.split())) for i,a in enumerate(counts)])

if __name__=='__main__':
    screen()
