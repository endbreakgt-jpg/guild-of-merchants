"""Independent acceptance checks on exported tallies and the prior R1 board."""
from gom_c02c_mr5b2e1a4b_commercial_capacity_quotes import *

def disjoint(groups):
    seen=set()
    for g in groups:
        assert not seen.intersection(g)
        seen.update(g)

def audit(file,rows,e,t,out):
    def records(name):
        return read(str(out)+'_'+name+'.csv')
    for i in ('actor','payer','physical','order'):
        try:
            disjoint([{i,'x'},{i,'y'}])
        except AssertionError:
            continue
        raise AssertionError(i)
    assert gapcheck([0,0,0])==3 and gapcheck([0,1,0])==1
    assert gapcheck([0,None,0]) is None
    focus=unique(records('focus'),lambda x:int(x['job']))
    sizes={x['product_id']:int(x['carry_size']) for x in read('data/economy_v1/products.csv') if x['carry_size']}
    qty=Counter()
    arrived=Counter()
    road=Counter()
    for r,(d,b,o,_,_) in zip(rows,map(json.loads,file.open()),strict=True):
        assert d==r['day']-1
        for j in r['shipment']['jobs']:
            p=j['pid']
            qty[p]+=j['quantity']
            if p in ['PR024','PR083','PR006']:
                x=focus.pop(j['job_id'])
                assert int(x['buy'])==b[j['buy']]['id'] and int(x['sell'])==b[j['sell']]['id']
                eq(float(x['ask']),o[j['sell']]['price'])
                eq(float(x['bid']),o[j['buy']]['price'])
                assert int(x['day'])==d and not x['packed']
        for j in r['received']['jobs']:
            arrived[j['pid']]+=j['quantity']
    assert not focus
    for j in rows[-1]['bg'].values():
        road[j['pid']]+=j['quantity']
    assert arrived+road==qty
    assert qty==Counter({x['pid']:int(x['slots']) for x in records('risk')})
    assert sum(v*sizes[p] for p,v in qty.items())==568
    assert len(qty.keys()-set(P))==20 and set(P)-qty.keys()=={'PR073'}
    cases=records('alternatives')
    assert len(unique(cases,lambda x:(x['job'],x['actor'])))==243
    assert sum(int(x['screen']) for x in cases)==0
    assert sum(IRON in b and any(k.endswith('/PR053/sell') for k in b) for _,b,*_ in map(json.loads,file.open()))==57
    assert {k.split('/')[0] for snap in t.values() for k in snap[2] if k.endswith('/PR053/sell')}=={A,B}
    # One first-actor snapshot, several uses of a common seller. Never pool changing turns.
    examples=[]
    for (d,id),snap in sorted(t.items()):
        pool=[]
        sk=B+'/free/PR053/sell'
        b=snap[2]
        if sk not in b:
            continue
        for k in sorted(b):
            if k[:6] not in (Y,Z) or not k.endswith('/PR053/buy'):
                continue
            q,_=e.price(snap,id,B,k,ALL)
            if q:
                tokens={('actor',id),('physical',B,'PR053'),('order',b[k][0]),('order',b[sk][0]),
                        ('payer',tuple(b[k][6])),('payer',tuple(b[sk][6]))}
                if q[4]:
                    tokens.add(('actor',q[4]))
                pool.append(((k,q),tokens))
        if len(pool)<2 or not any(k==IRON for (k,q),_ in pool):
            continue
        pool.sort(key=lambda pair:pair[0][0]!=IRON)
        chosen=pack(pool)
        disjoint([tokens for option,tokens in pool if option in chosen])
        assert len(chosen)==1 and chosen[0][1][0]<=b[sk][5]
        for (k,q),tokens in pool:
            examples.append(dict(day=d,id=id,sell=b[sk][0],buy=b[k][0],purpose=k,available=b[sk][5],units=q[0],
                                 peer=q[4],accepted=int((k,q) in chosen)))
        break
    write(out,'allocation',examples)
    print('audit PASS',sum(qty.values()),sum(arrived.values()),sum(road.values()))

def gapcheck(seq):
    if None in seq:
        return None
    gap=longest=0
    for v in seq:
        gap=(gap+1)*int(v==0)
        longest=max(longest,gap)
    return longest
