"""Geographic allocation only. No cash or game transactions."""
from gom_c02c_mr5b2e1a4a_bulk_network_roads import *
from heapq import heappop,heappush

def paths(nodes,edges):
    graph=defaultdict(list)
    inf=float('inf')
    dist={(a,b):0 if a==b else inf for a in nodes for b in nodes}
    for i,(a,b,t) in edges.items():
        graph[a].append((b,t,i))
        graph[b].append((a,t,i))
        dist[a,b]=dist[b,a]=t
    for k in nodes:
        for a in nodes:
            for b in nodes:
                dist[a,b]=min(dist[a,b],dist[a,k]+dist[k,b])
    routes=defaultdict(list)
    for a in nodes:
        queue=[(0,(),(a,))]
        best={}
        while queue:
            t,ids,seq=heappop(queue)
            b=seq[-1]
            if t>best.get(b,inf):
                continue
            best[b]=t
            routes[a,b].append((t,ids,seq))
            for c,d,i in graph[b]:
                if c not in seq:
                    heappush(queue,(t+d,ids+(i,),seq+(c,)))
        for b in nodes:
            assert dist[a,b]==best.get(b,inf)
    return routes

def allocate(net,paths,reverse=False):
    left=net.copy()
    choices=[(t,a,b,ids,seq) for a in net if net[a]>1e-8 for b in net if net[b]<-1e-8
             for t,ids,seq in paths.get((a,b),[])]
    choices.sort(reverse=reverse)
    choices.sort(key=lambda x:x[0])
    flows=[]
    for t,a,b,ids,seq in choices:
        q=min(left[a],-left[b])
        if q>1e-8:
            left[a]-=q
            left[b]+=q
            flows.append((a,b,t,ids,seq,q))
    for c,v in net.items():
        assert left[c]*v>=0
        eq(abs(v),abs(left[c])+sum(f[-1] for f in flows if c in f[:2]))
    return flows,left

def loads(flows,edges,width):
    roads=Counter()
    hubs=Counter()
    check=0
    for a,b,t,ids,seq,q in flows:
        check+=t*q*width
        for i,c in zip(ids,seq[:-1],strict=True):
            roads[i,int(c!=edges[i][0])]+=q*width
        for c in seq[1:-1]:
            hubs[c]+=q*width
    eq(check,sum(v*edges[i][2] for (i,side),v in roads.items()))
    return roads,hubs

def test():
    e={'1':('A','B',1),'2':('B','C',1),'3':('C','D',1)}
    path=paths('ABCD',e)
    f,left=allocate(dict(A=10,B=-2,C=-2,D=-6),path)
    r,h=loads(f,e,1)
    assert [r[i,0] for i in e]==[10,8,6] and sum(x[-1] for x in f)==10
    f,left=allocate(dict(D=6,A=-8),path)
    back,_=loads(f,e,2)
    assert left['A']==-2 and all(back[i,1]==12 for i in e) and (r+back).total()==60
    e.update({'4':('A','C',2)})
    path=paths('ABCDE',e)
    for rev in [False,True]:
        f,left=allocate(dict(A=8,C=-2,D=-3,E=-9),path,rev)
        assert left['E']==-9 and left['A']==3 and len(f)==2
        assert f[0][3][0]==('4' if rev else '1')
        f,left=allocate(dict(A=3,B=2,D=-5),path,rev)
        assert loads(f,e,1)[0]['3',0]==5
    print('fixtures PASS')

def run(out):
    path=paths(C,E)
    assert len(path)==len(C)**2
    rows=read(str(out)+'_cities.csv')
    edges=[]
    points=[]
    pairs=[]
    residual=[]
    hist=[]
    for rev in [False,True]:
        road=Counter()
        hub=Counter()
        for p in P:
            net={x['city']:float(x['net']) for x in rows if x['pid']==p}
            f,left=allocate(net,path,rev)
            r,h=loads(f,E,size[p])
            road.update(r)
            hub.update(h)
            days=Counter()
            for a,b,t,ids,seq,q in f:
                days[t]+=q
                pairs.append(dict(reverse=int(rev),pid=p,src=a,dest=b,days=t,quantity=q,load=q*size[p],
                                  path=' '.join(ids),alternatives='|'.join(' '.join(i) for _,i,_ in path[a,b] if i!=ids)))
            for t,n in sorted(days.items()):
                hist.append(dict(reverse=int(rev),pid=p,days=t,quantity=n,load=n*size[p]))
            for c in C:
                residual.append(dict(reverse=int(rev),pid=p,city=c,supply=max(0,net[c]),need=max(0,-net[c]),
                                     unused=max(0,left[c]),unmet=max(0,-left[c])))
        ranking=sorted(E,key=lambda i:(-round(road[i,0]+road[i,1],7),i))
        for k,i in enumerate(ranking,1):
            edges.append(dict(reverse=int(rev),rank=k,edge=i,forward=road[i,0],backward=road[i,1],
                              total=road[i,0]+road[i,1]))
        for c in sorted(C,key=lambda c:(-hub[c],c)):
            points.append(dict(reverse=int(rev),city=c,through=hub[c]))
    for name,v in [('loads',edges),('hubs',points),('paths',pairs),('residual',residual),('distance',hist)]:
        write(out,name,v)

if __name__=='__main__':
    test()
    run(sys.argv[1])
