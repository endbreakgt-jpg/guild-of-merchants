"""Small synthetic checks and negative controls, with assertions enabled."""
from gom_c02c_mr5b2e1_staple_diagnosis_supply import span,trace,days,eq,ratio,household
from gom_c02c_mr5b2e1_staple_diagnosis_price import price, M, limit, allocate, status, opportunity
from gom_c02c_mr5b2e1_staple_diagnosis_carrier import terms

assert __debug__
def reject(fn,*args):
    try:
        fn(*args)
    except AssertionError:
        return
    raise AssertionError('accepted invalid record')

reject(days,[{'day':120},{'day':122}],2)
reject(days,[{'day':120},{'day':120}],2)
reject(eq,6383.56,6383.57)
assert span([138,139,140,141,144])==(138,5,4)
assert list(trace('A',{'A':{'B'},'B':{'A'}}))==['A>B>A>cycle']
assert ratio(1,0) is None
assert household(dict(current=dict(normal=3,substituted=2,unmet=5,wanted=10),
    deferred=dict(decay=0,discard_open=0,discard_close=0,old=3,accrued=0,closing=1,repaid=2)))[0]==.5
# 11 wheat -> 10 flour -> 10 bread. One unit in transit, one reserved against it.
for u,expected in [(0,[10]*5),(.5,[10.5,11.25,12.5,15,17.5]),(1,[11,12.5,15,20,25])]:
    for m,x in zip(M,expected):
        eq(price(dict(reference=10,urgency=u),m),x)
assert (limit(50,5,11),limit(50,5,25),2*(25-11))==(4,2,28)
assert allocate(50,[(5,11),(5,25)])==4
assert terms(5,1,1,10,11,29,20,1,1)==(2,3.5,'sell')
assert terms(5,1,1,10,25,29,0,1,1)==(2,3.5,'buy')
assert terms(5,1,1,10,25,9,0,1,1)[0]==0
assert terms(5,1,1,10,9,100,100,1,1)[0]==0
assert [status(*x) for x in [(0,None,0),(1,None,50),(1,51,50),(1,50,50)]]==['met','unknown','unit_cash_short','unit_cash_ok']
note=dict(status='known',observed_day=120,received_day=123,rows={'k':dict(pid='a',side='buy',registered=True,qty=1,price=11)})
def test(d):
    return opportunity(d,50,{'a':[10,1,1]},note,.1,[(0,1),(2,1)])
assert test(122) is None and test(134) is None and test(123)['a'][0]<0
from gom_c02c_mr5b2e1_staple_diagnosis_supply import balance, Counter, K
from gom_c02c_mr5b2e1_staple_diagnosis_price import replacement

zero=(0,0,0,0)
chain=[]
for pid,base,out,used,eaten,road in [('PR003',11,0,11,0,0),('PR083',0,10,10,0,0),('PR017',0,10,0,9,1)]:
    flow=Counter(base_output=base,processing_output=out,processing_input=used,
        current_normal_used=eaten,rated=base+out,rated_use=used,reserved=road)
    end=(0,0,0,road)
    chain.append(balance(120,120,pid,K[pid],flow,zero,end))
    if used:
        flow['processing_input']*=2
        reject(balance,120,120,pid,K[pid],flow,zero,end)
for index,expected in [(18,15),(19,15),(20,-1.5),(13,9)]:
    eq(sum(line[index] for line in chain),expected)

def classify(qty,stock,cash):
    bids={} if qty is None else {'PR003':(qty,dict(reference=10,urgency=1))}
    return replacement(3,bids,1.1,cash,{'PR003':stock})[2:]
assert classify(None,5,50)==('unknown','na')
assert classify(1,5,50)==('unit_cash_ok','order_low')
assert classify(5,1,50)==('unit_cash_ok','export_low')
assert classify(5,5,20)==('unit_cash_short','both_ok')
assert classify(1,1,20)==('unit_cash_short','both_low')
assert classify(3,3,33)==('unit_cash_ok','both_ok')
print('synthetic OK')
