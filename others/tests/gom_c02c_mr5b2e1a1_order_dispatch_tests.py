from gom_c02c_mr5b2e1a1_order_dispatch_report import *
from gom_c02c_mr5b2d_logistics_evaluation_check import opportunity
from copy import deepcopy
assert __debug__
s=0
for d,w,n,x in [(139,1,1,1),(140,1,.2,2),(141,0,0,0),(142,1,.1,1),(143,1,0,0),(144,1,.1,1)]:
    s=streak(s,w,n)
    assert s==x
assert remaining(10,{'PR003':4,'PR017':2})==3
assert remaining(7,{'PR003':4,'PR017':2})==0
a=('PR003',8,20,4,1)
b=('PR017',10,21,2,2)
def offer(lines,need=4,cap=30,buyer=100,seller=100,cash=100,cost=2,wide=False,single=None):
    fares=[dict(days=1,total=cost)]*(cap+1)
    before=deepcopy(lines)
    q=simulate(lines,need,cap,buyer,seller,cash,fares,'RE0001','RE0003',wide,single)
    assert before==lines
    return q
assert offer([a,b])[0]==4 and offer([a,b],single='PR003')[0]==1
assert offer([a],wide=True)[0]==4
assert offer([a],cap=5,wide=True)[0]==offer([a],cap=5)[0]==1
assert offer([a],buyer=7,wide=True)[0]==0
assert offer([a,b],buyer=16)[0]<=1.5
assert offer([a,a])[0]==1
assert offer([a,b],cash=0)[1]=='fare'
assert offer([a],cost=6)[1]=='loss' and offer([a,b],cost=6)[1]=='ok'
assert offer([a],need=.999)[0]==0
assert offer([('PR003',8,None,4,1)])[0]==0
assert offer([a],need=0,wide=True)[0]==0
assert offer([],wide=True)[0]==0
assert offer([('PR003',8,20,0,1)],wide=True)[0]==0
assert opportunity(134,100,{},dict(status='known',observed_day=120,received_day=121),0,[]) is None
print('B02-04 static PASS')
