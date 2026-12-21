from gom_c02c_mr5b2e1a4b_commercial_capacity_quotes import *
from copy import deepcopy

def test():
    assert __debug__
    q,r,s=direct(1,5,1,10,10,100,100,1,1)
    rewards,storage,cost,buy,sell=relay_price(4,5,6,7,[1,1],.02)
    assert sell and not buy and min(rewards[0]-4,rewards[1]-6)>=0
    assert r<5 and r*2>5
    assert [r,r*2,r*2-5-2,storage,cost,margin(1,10,20,.1,3,2)/2]==[4.25,8.5,1.5,2,18,1.5]
    assert direct(1,5,1,10,10,1,100,1,1)[0]==0
    assert not via(A,Z) and (B,Y,Z) in [p for p,i in via(B,Z)]
    assert all(V[i]=={i} for i in range(1,7))
    for key in ['stock','order','payer','actor']:
        assert pack([(1,{key,'a'}),(2,{key,'b'}),(3,{'c'})])==[1,3]
    e=Estimate({'n':{}},{'n':{B+Y:[2,.05,0,True]}})
    key=Y+'/household/PR053/buy'
    sk=B+'/free/PR053/sell'
    b={sk:[1,18,10,120,99,18,[],True],key:[2,18,12,120,999,18,[],True]}
    a=[A,100,30,0,False,False,False,{B:{'rows':{}},Y:{'rows':{}}},{},None,False]
    x=[126,'n',b,{'n':a},{},{}]
    snap=deepcopy(x)
    def run(i):
        return e.price(x,'n',B,key,V[i])
    seq=[run(i) for i in range(8)]
    assert seq==[run(i) for i in reversed(range(8))][::-1] and x==snap
    assert all(not z for z,_ in seq[:7]) and seq[7][0][0]==12
    assert run(0)[1]=={'position','info'} and run(1)[1]=={'position'} and run(2)[1]=={'info'}
    a[0]=B
    for c,k in [(B,sk),(Y,key)]:
        a[7][c]['rows'][k]=dict(id=b[k][0],price=b[k][2],qty=18)
    assert run(0)[0][0]==6 and run(4)[0][0]==12
    a[4]=True
    assert run(0)[1]=={'busy'} and run(3)[0]
    a[4]=False
    e.geo['n'][B+Y][-1]=False
    assert run(0)[1]=={'area'} and run(5)[0]
    e.geo['n'][B+Y]=[20,0,0,True]
    assert run(0)[1]=={'loss'} and run(6)[0][2]<0
    b[sk][5]=0
    assert 'stock' in run(7)[1]
    assert 'absent' in e.price(x,'n',B,key.replace('053','006'),ALL)[1]
    assert 'absent' in e.price(x,'n',B,key.replace(Y,Z),ALL)[1]
    print('quote fixtures PASS')

if __name__=='__main__':
    test()
