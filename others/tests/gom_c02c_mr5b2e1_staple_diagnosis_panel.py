"""Validate production Godot quote results with an independent cash and quantity replay."""
import json,sys
from pathlib import Path
from gom_c02c_mr5b2e1_staple_diagnosis_carrier import terms
from gom_c02c_mr5b2e1_staple_diagnosis_price import M,price

assert __debug__
root=Path(sys.argv[1])
for name,marker in [('cart','MIXED PASS [0, 2, 2, 2, 2]'),('mixed','direct shrink PASS'),('quote','QUOTE PASS [0, 2, 2, 2, 2]'),('r1','R1 PASS')]:
    log=(root/(name+'.log')).read_text()
    assert '4.3.stable.official.77dcf97d8' in log and 'ERROR' not in log and marker in log
assert log.count('factory [')==log.count('consume [')==3
rows=json.loads(next(l[6:] for l in log.splitlines() if l.startswith('PANEL ')))
def cart(bid,cash,stock,fare,large):
    seller=4+large
    quantities=[]
    rewards=0
    for ask,size in [(10,1+large),(8,1)]:
        q,r,payer=terms(min(2,stock),size,2,ask,bid,cash,seller,1,1)
        quantities.append(q)
        stock-=q
        cash-=q*ask+r*(payer=='buy')
        seller-=r*(payer=='sell')
        rewards+=r
    return [rewards>=fare,quantities,cash,seller]
def relay(bid,rear,cash):
    for q in [2,1]:
        pay=3+q
        due=10*q+2*pay+q
        if pay>=max(4,rear) and due<=min(cash,q*bid):
            return q
    return 0
for i,(m,row) in enumerate(zip(M,rows,strict=True)):
    bid=min(price(dict(reference=10,urgency=1),m),price(dict(reference=12,urgency=.5),m))
    assert row==[bid,cart(bid,40,4,7.9,0),cart(bid,40,4,8.75,1),cart(bid,40,4,8.4,1),
                 cart(bid,100,3,7.4,0),relay(bid,5,40),relay(bid,5.5,40),relay(bid,4,20)]
    def quantities(r):
        return [sum(v[1]) if v[0] else 0 for v in r[1:5]]+r[5:]
    pairs=list(zip(quantities(rows[0]),quantities(row)))
    print(i,quantities(row),sum(a==0<b for a,b in pairs),sum(a>0==b for a,b in pairs),sum(a>b>0 for a,b in pairs))
print('panel OK')
