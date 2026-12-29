"""Check geography and the actual dispatch clock, including zero-traffic roads."""
import json,sys
from collections import Counter,defaultdict
from gom_c02c_mr5b2e1b1_tool_supply_model import read,write,unique,eq,Path,windows

def master(name):
    return read('data/economy_v1/'+name+'.csv')

P='PR001 PR016 PR073 PR053 PR052 PR003 PR022 PR042'.split()
cities=unique(master('cities'),lambda x:x['city_id'])
C=sorted(cities)
size={}
products=[]
for p,name,n in zip(P,'丸太 板材 石材 木炭 鉄鉱石 小麦 大麦 ライ麦'.split(),[8,4,10,5,6,5,5,5],strict=True):
    r,=[x for x in master('products') if x['product_id']==p]
    assert r['name']==name and int(r['carry_size'])==n
    size[p]=n
    products.append(dict(**r,value_per_size=int(r['base_price'])/n))
legacy=unique(read('data/cities.csv'),lambda x:x['city_id'])
assert cities.keys()==legacy.keys() and len(C)==24
rank={c:int(x['rank_candidate']) for c,x in cities.items()}
assert all(legacy[c]['CityRANK']==cities[c]['legacy_rank'] for c in C)
E={}
adj=defaultdict(dict)
roads={}
for x in read('data/routes.csv'):
    i,a,b,t=x['route_id'],x['from'],x['to'],int(x['days'])
    assert i and i not in E and a!=b and t>0 and b not in adj[a]
    E[i]=(a,b,t)
    adj[a][b]=adj[b][a]=i
    roads[i]=dict(a=a,b=b,days=t,rank2=rank[a]+rank[b])
assert len(E)==30 and set(adj)==set(C)

def tick(old,r,closed=False):
    if closed:
        return 0,old
    return divmod(old+r,80)

def local():
    assert tick(75,6)==(1,1) and tick(1,6)==(0,7)
    assert tick(79,6,True)==(0,79) and tick(79,6)==(1,5)
    # One unit across both directions and products. A missing buyer cannot relay.
    def choose(jobs,n):
        out=[]
        while n and jobs:
            k=max(jobs,key=jobs.get)
            if not jobs[k]:
                break
            jobs[k]-=1
            n-=1
            out.append(k)
        return out,n
    assert choose({'AB coal':1,'BA ore':2},1)==(['BA ore'],0)
    assert choose({'AB coal':0},1)==([],1)
    assert choose({},1)==([],1)

def data(file,count=60):
    h,*rows,last=map(json.loads,Path(file).open())
    assert last==dict(day=119+count,complete=True,rng=197902706)
    assert [x['day'] for x in [h['initial']]+rows]==list(range(119,120+count))
    board=list(map(json.loads,Path(str(file)+'.board').open()))
    assert [x[0] for x in board]==list(range(119,119+count))
    return h,rows,board

def audit(rows,board,out):
    carry=Counter()
    table=[]
    counts=defaultdict(Counter)
    for r,(d,orders,offers,actual,closed) in zip(rows,board,strict=True):
        s=r['shipment']
        assert actual==roads and not closed and d==s['day']==r['day']-1
        for i,(a,b,t) in E.items():
            n,carry[i]=tick(carry[i],rank[a]+rank[b])
            jobs=[j for j in s['jobs'] if j['route']==i]
            used=sum(j['quantity'] for j in jobs)
            assert s['ticks'][i]==carry[i] and s['slots'].get(i,0)==n
            assert n>=used and n-used==s['unused'].get(i,0)
            for j in jobs:
                assert {a,b}=={j['src'],j['dest']} and j['eta']==d+t
                assert j['buy_id']==orders[j['buy']]['id'] and j['sell_id']==orders[j['sell']]['id']
                assert j['ask']<=offers[j['buy']]['price']
            if n:
                table.append(dict(day=d,road=i,slots=n,unused=n-used,remainder=carry[i],
                    cargo=' '.join(j['src']+'/'+j['pid']+'/'+str(j['quantity']) for j in jobs)))
            for l,h in windows:
                if l<=d+1<=h:
                    counts[i,l,h].update(slots=n,used=used,bulk=sum(j['quantity'] for j in jobs if j['pid'] in P))
    summary=[]
    for i,(a,b,t) in E.items():
        for l,h in windows:
            x=counts[i,l,h]
            summary.append(dict(edge=i,a=a,b=b,days=t,ra=rank[a],rb=rank[b],first=l-1,last=h-1,
                                **x,unused=x['slots']-x['used']))
        assert sum(counts[i,l,h]['slots'] for l,h in windows if h-l==19)==counts[i,120,179]['slots']
    write(out,'products',products)
    write(out,'roads',summary)
    write(out,'slots',table)
    print('roads PASS',len(rows),len(table),sum(x['unused'] for x in table))

if __name__=='__main__':
    local()
    h,rows,b=data(sys.argv[1],int(sys.argv[3]))
    audit(rows,b,sys.argv[2])
