"""Audit the ale experiment against PR83 and the independent Python household model."""
import hashlib
import json
import sys
from collections import Counter
from pathlib import Path
from gom_c02c_mr3_regional_price_check import Definition
from gom_c02c_mr5bbb1_road_shock_check import clean, read, graph

CITY = 'RE0003'
ALE = 'PR007'
DRINKS = (ALE,'PR015','PR051','PR032')
SCHEDULE = dict(city=CITY,group='DG10',pid=ALE,factor=3,start=134,end=144,mode='ale_v1')
CONTROL = '4db0f403467d51fbd2a952e0debe27ffb5e82a7243b7c38b431916fa49ed6568'
model = Definition().household


def eq(a,b):
    assert abs(a-b)<1e-8,(a,b)


def plans(prices,city=CITY):
    return model.price_plans({(city,p):v for p,v in prices.items()})


def wanted(price_plans,city,factor):
    result = Counter()
    for tier in ('low','mid','high'):
        _,u,_,shares = price_plans[city,'DG10',tier]
        for p,s in shares.items():
            result[p] += u*s/model.k[p]*(factor if p==ALE else 1)
    return result


def verify_day(f,prices):
    d = f['day']
    mult = 3 if 134<=d<144 else 1
    state = f['demand_state']
    assert state['factor']==mult
    payload = json.dumps([SCHEDULE,d,mult,f['digest']],sort_keys=True,separators=(',',':'))
    assert state['fingerprint']==hashlib.sha256(payload.encode()).hexdigest()
    a = f['ale']
    assert prices==a['prices']
    base = plans(prices)
    qty = wanted(base,CITY,mult)
    sub,used = Counter(),Counter()
    for e in a['substitutions']:
        src,dst = e['source'],e['target']
        assert e['phase']=='current' and e['city_id']==CITY and e['group_id']=='DG10'
        assert src!=dst and src in DRINKS and dst in DRINKS and dst!='PR032'
        assert e['quantity']>0 and e['class'] in a['classes']
        eq(e['fulfillment'],model.k[dst]*e['quantity'])
        sub[e['class'],src] += e['fulfillment']
        used[dst] += e['quantity']
    assert set(a['classes'])=={'low','mid','high'}
    for tier,row in a['classes'].items():
        u0,u,index,shares = base[CITY,'DG10',tier]
        pr,now = row['price'],row['current']
        total = u+(mult-1)*u*shares[ALE]
        eq(pr['u0'],u0)
        eq(pr['index'],index)
        eq(pr.get('ordinary_u',pr['u']),u)
        eq(pr['u'],total)
        eq(now['wanted'],total)
        eq(row['deferred']['closing'],0)
        normal = replaced = 0
        for p in DRINKS:
            amount = u*shares[p]*(mult if p==ALE else 1)
            eq(pr['shares'][p]*total,amount)
            eq(pr['quantities'][p]*model.k[p],amount)
            product = now['products'][p]
            eq(product['wanted'],amount)
            fraction = min(1,a['available'].get(p,0)/qty[p]) if qty[p] else 1
            eq(product['normal_quantity']*model.k[p],amount*fraction)
            missing = amount*(1-fraction)
            eq(product['unmet_before_substitution'],missing)
            assert sub[tier,p]<=.6*missing+1e-8
            normal += amount*fraction
            replaced += sub[tier,p]
        eq(now['normal'],normal)
        eq(now['substituted'],replaced)
        eq(now['unmet'],total-normal-replaced)
    for p in DRINKS:
        flow = f['flows'][CITY].get(p,{})
        available = a['available'].get(p,0)
        eq(flow.get('current_normal_used',0),min(qty[p],available))
        eq(flow.get('current_substitute_used',0),used[p])
        assert used[p]+min(qty[p],available)<=available+1e-8
    entry, = a['forecast']
    assert entry['offset']==0 and entry['reason']=='household'
    eq(entry['qty'],wanted(plans(f['reference'][CITY]),CITY,mult)[ALE])


def verify_header(h):
    assert h['demand_shock']==SCHEDULE and not h['shock']
    assert h['seed']==40401 and h['scale']=='0.025' and h['mode']=='D'


def check(raw):
    for name in ('S0','S2'):
        path = raw/(name+'.jsonl')
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        assert digest==json.loads((raw/'verified'/(name+'.json')).read_text())['sha256']
        if name=='S0':
            info = json.loads((raw/'verified/S0.json').read_text())
            assert info['state_hash']=='60bfed79e4a573e65ffe9fdf4dc4d698df616da1da6aaffd70d60cea506e52e6'
            if digest!=CONTROL:
                print('Regenerated S0 with matching state sequence, not original PR83 bytes')
    h0,control = read(raw/'S0.jsonl')
    h,rows = read(raw/'S2.jsonl')
    verify_header(h)
    assert len(rows)==45
    for k in ['seed','scale','settings','meta','geo','engine','mode','digest','graph','areas']:
        assert h[k]==h0[k]
    prices = h['opening_prices']
    for d,(f,b) in enumerate(zip(rows,control,strict=True),120):
        assert d==f['day']==b['day'] and graph(f['road']['graph'],False)==graph(h['graph'],False)
        if d<134:
            assert f['digest']==b['digest']
        if d<=134:
            assert clean(f['events'])==clean(b['events'])
            assert clean(f['background'][0])==clean(b['background'][0])
        verify_day(f,prices)
        prices = f['reference'][CITY]
    print('S0/S2 OK',len(rows))


if __name__=='__main__':
    check(Path(sys.argv[1]))
