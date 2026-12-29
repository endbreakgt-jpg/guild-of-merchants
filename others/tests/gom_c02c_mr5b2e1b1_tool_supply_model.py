"""Read-only supply diagnostics. All product quantities are unrounded until export."""
import csv,math
from pathlib import Path
from collections import Counter
from gom_c02c_mr5b2e1_staple_diagnosis_supply import K,windows,holdings,city
from gom_c02c_mr5b2a_relay_foundation_check import eq,physical

ORE,COAL,IRON,TOOL,PARTS='PR052 PR053 PR036 PR057 PR088'.split()
PRODUCTS=(ORE,COAL,IRON,TOOL,PARTS)
LIMITS=(.5,.75,.85,1.)
EPS=1e-9
ROOT=Path(__file__).parent
PREV='gom_c02c_mr5b2e1a3_carrier_evaluation_'

def read(p):
    with open(p,encoding='utf-8-sig') as f:
        return list(csv.DictReader(f))

def write(prefix,name,rows):
    assert rows
    with open(str(prefix)+'_'+name+'.csv','w') as f:
        w=csv.DictWriter(f,fieldnames=list(rows[0]),lineterminator='\n')
        w.writeheader()
        for row in rows:
            w.writerow({k:round(v,9) if isinstance(v,float) else v for k,v in row.items()})

def unique(seq,key):
    out={}
    for x in seq:
        k=key(x)
        assert k not in out,k
        out[k]=x
    return out

def rates():
    def master(name):
        return read('data/economy_v1/'+name+'.csv')
    shares={(x['city_id'],x['type_id'],x['recipe_no']):float(x['share_pct']) for x in master('recipe_shares')}
    out={}
    for kind in ('base','processing'):
        for a in master(kind+'_placements'):
            t,c=a['type_id'],a['city_id']
            if t not in ('B_IRON','B_GRAIN','CHARCOAL','IRON','SMITH'):
                continue
            scale,suit,tech=[float(a[k]) for k in ('scale','suitability','technology')]
            specs=[]
            if t=='B_GRAIN':
                specs=[('',p,float(x['qty_per_B']),100) for x in master('grain_outputs')
                       if x['city_id']==c for p in [x['product_id']]]
            elif t=='B_IRON':
                specs=[('',x['product_id'],float(x['qty_per_B']),100) for x in master('base_outputs') if x['type_id']==t]
            else:
                specs=[(x['recipe_no'],x['output_pid'],float(x['base_output']),shares[c,t,x['recipe_no']])
                       for x in master('recipes') if x['type_id']==t]
            assert specs
            for number,p,b,share in specs:
                key=c+':'+t
                if number:
                    key+=':'+number
                n=b*scale*suit*tech*share/100
                inputs={x['product_id']:n*float(x['qty_per_output']) for x in master('recipe_inputs')
                        if x['type_id']==t and x['recipe_no']==number}
                out[key,p]=dict(site=key,pid=p,scale=scale,suit=suit,tech=tech,base=b,share=share,
                                rated=n,inputs=' '.join(f'{k}={v:.9g}' for k,v in inputs.items()))
                if t=='IRON':
                    eq(inputs[ORE],.9)
                    eq(inputs[COAL],.3)
    assert {k for k,p in out if p==ORE}=={'RE0014:B_IRON','RE0015:B_IRON'}
    eq(sum(x['rated'] for (k,p),x in out.items() if p==ORE),.91)
    eq(out['RE0016:IRON:1',IRON]['rated'],.3)
    for j,p,s in [('1',TOOL,80),('2',PARTS,20)]:
        eq(out['RE0016:SMITH:'+j,p]['share'],s)
    return out


def limits(inputs):
    fractions={}
    for p,x in inputs.items():
        eq(x['allocated'],x['used']+x['unused'])
        eq(x['desired'],x['used']+x['unmet'])
        if x['desired']>EPS:
            fractions[p]=x['allocated']/x['desired']
    f=min(fractions.values(),default=1.)
    return f,sorted(p for p,v in fractions.items() if f<1-EPS and abs(v-f)<EPS)


def factor(low,f,started=True):
    assert 0<=f<=1+EPS
    if not started:
        return 1.
    return low+(1-low)*f


def share(domestic,incoming):
    if incoming is not None and domestic+incoming:
        return 100*incoming/(domestic+incoming)


def order(r,previous):
    raw=max(0,r['deficit']-r['end_owned'])
    eq(raw,r['raw'])
    if not (r['trigger'] or previous):
        return 0
    if r['small_net'] is not None and r['small_net']>=1-EPS:
        return 1
    return math.floor(raw)


def exposure(own,others,claim):
    assert min(own,others,claim)>=0
    return claim>EPS and own+EPS<claim and others>EPS


def tests(initial):
    def row(a,u):
        return dict(allocated=a,desired=1,used=u,unused=a-u,unmet=1-u)
    assert limits({'a':row(.5,.5),'b':row(1,.5)})==(.5,['a'])
    assert limits({'a':row(0,0),'b':row(0,0)})==(0,['a','b'])
    assert limits({'a':row(1,1)})==(1,[])
    eq(.3*.5*limits({'a':row(1,1)})[0],.15)
    assert factor(.5,0,False)==1 and share(1,0)==0 and share(0,0) is None and share(1,None) is None
    for f in (0,.5,1):
        values=[factor(l,f) for l in LIMITS]
        assert values==sorted(values) and max(values)<=1
        eq(values[0],.5+.5*f)
        if f==1:
            assert min(values)==1
    r=dict(trigger=True,small_net=.15,deficit=.05,end_owned=0,raw=.05)
    assert order(r,False)==0 and order(dict(r,small_net=1),False)==1
    r.update(trigger=False,small_net=None,deficit=1.5,raw=1.5)
    assert order(r,True)==1 and order(r,False)==0
    r.update(trigger=True,raw=.5,end_owned=1)
    assert order(r,True)==0
    assert exposure(.01,.04,.05) and not exposure(.05,.04,.05)
    for fn in [lambda:unique([1,1],int),lambda:physical(dict(initial,funds=dict(initial['funds'],player=501))),
               lambda:physical(dict(initial,fleet=initial['fleet'][:-1]))]:
        try:
            fn()
        except AssertionError:
            continue
        raise AssertionError('negative control failed')
    print('local checks PASS')
