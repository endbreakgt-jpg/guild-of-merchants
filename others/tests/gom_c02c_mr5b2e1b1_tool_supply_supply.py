"""Actual domestic accounts. Sum stocks once, movement and reservations are memo columns."""
import sys,json,hashlib
from gom_c02c_mr5b2e1b1_tool_supply_model import *
from gom_c02c_mr5b2e1a2_carrier_position_check import check,compare
from gom_c02c_mr5b2e1a3_carrier_evaluation_audit import reference


def load(path):
    assert hashlib.file_digest(path.open('rb'),'sha256').hexdigest()=='0cfbe0d60ac3e216981f15e70fdd7f8cc2b33f6f81f6cda56a88d50ee599881b'
    h,*rows,last=map(json.loads,path.open())
    assert last==dict(day=179,complete=True,rng=197902706)
    reference('R1',h,rows)
    state=unique([h['initial']]+rows,lambda r:r['day'])
    assert sorted(state)==list(range(119,180))
    return state


def moves(r):
    for e in r['arrivals']:
        for j in e['trip']['jobs']:
            yield 'direct',j
    for j in r['received']['jobs']:
        yield 'background',j
    for j in r['contracts'].values():
        if j.get('delivered')==r['day']:
            yield 'relay',j


def balance(state,output):
    table=[]
    for lo,hi in windows:
        s=state[lo-1]
        end=state[hi]
        for pid in PRODUCTS:
            a=holdings(s,pid)
            b=holdings(end,pid)
            flow=Counter()
            transit=Counter()
            for d in range(lo,hi+1):
                r=state[d]
                for market in r['flows'].values():
                    flow.update(market.get(pid,{}))
                for kind,j in moves(r):
                    if j['pid']==pid:
                        transit[kind]+=j['quantity']
                for e in r['npc']:
                    if e.get('pid')==pid and 'side' in e:
                        transit[e['side']]+=e['quantity']
            arrivals=flow['incoming']
            assert arrivals==0
            prod=flow['base_output']+flow['processing_output']
            raw=flow['processing_input']
            maintenance=flow['maintenance_used']
            other=sum(flow[k+'_used'] for k in ('business','public','supplement','current_normal',
                                               'current_substitute','deferred_normal','deferred_substitute'))
            eq(sum(a)+prod+arrivals+flow['correction']-raw-maintenance-other,sum(b))
            reserved=sum(j['remaining'] for j in end['receipts'].values() if j['pid']==pid)
            eq(reserved,b[2]+b[3])
            table.append(dict(lo=lo,hi=hi,pid=pid,opening=sum(a),town0=a[0],merchant0=a[1],depot0=a[2],road0=a[3],
                              produced=prod,incoming=arrivals,import_pct=share(prod,arrivals),outgoing=0,
                              raw=raw,maintenance=maintenance,other=other,correction=flow['correction'],
                              direct=transit['direct'],relay=transit['relay'],background=transit['background'],
                              merchant_pick=transit['sell'],merchant_sale=transit['buy'],
                              reserved=reserved,town=b[0],merchant=b[1],depot=b[2],road=b[3],closing=sum(b)))
    write(output,'balance',table)


def process(state,output):
    details=[]
    summary=[]
    rated=rates()
    for d in range(120,180):
        ind=state[d]['detail']['industry']
        for (site,p),row in rated.items():
            if ':B_GRAIN' in site:
                continue
            if ':B_IRON' in site:
                x=ind['base'][site]
                eq(x['nominal_outputs'][p],row['rated'])
                eq(x['outputs'][p],row['rated']*x['rate'])
                continue
            x=ind['recipes'][site]
            eq(row['rated'],x['nominal'])
            eq(row['rated']*x['equipment'],x['desired'])
            fraction,bind=limits(x['inputs'])
            eq(x['input_fraction'],fraction)
            eq(x['output'],fraction*x['desired'])
            for pid,item in x['inputs'].items():
                eq(item['used'],fraction*item['desired'])
                details.append(dict(day=d,site=site,pid=p,rated=x['nominal'],equipment=x['equipment'],
                    target=x['desired'],output=x['output'],raw=pid,want=item['desired'],allocated=item['allocated'],
                    used=item['used'],unused=item['unused'],short=item['desired']-item['allocated'],
                    binding='+'.join(bind) or 'none'))
    write(output,'recipes',details)
    for lo,hi in windows:
        for (site,p),row in rated.items():
            if ':B_GRAIN' in site:
                continue
            base=':B_IRON' in site
            place=site if base else site.rsplit(':',1)[0]
            target=actual=0
            gaps=Counter()
            counts=Counter()
            for day in range(lo,hi+1):
                ind=state[day]['detail']['industry']
                x=ind['base' if base else 'recipes'][site]
                target+=row['rated']*x['equipment']
                actual+=x['outputs'][p] if base else x['output']
                if not base:
                    names=limits(x['inputs'])[1]
                    counts['+'.join(names) or 'none']+=1
                for k,v in ind['maintenance'].items():
                    if k.startswith(place+':'):
                        gaps[k.split(':')[2]]+=v['unmet']
            summary.append(dict(lo=lo,hi=hi,site=site,pid=p,rated=row['rated']*(hi-lo+1),equipped=target,
                                actual=actual,maintenance_days_qty=' '.join(f'{k}={v:.6g}' for k,v in gaps.items()),
                                binding_days=' '.join(f'{k}={v}' for k,v in counts.items())))
    write(output,'sites',summary)
    for k,v in [('want',54),('used',7.5)]:
        eq(sum(x[k] for x in details if x['raw']==ORE),v)


def food(state,output):
    result=[]
    for lo,hi in windows:
        for c in ('RE0007','RE0003'):
            x=Counter()
            for d in range(lo,hi+1):
                r=state[d]
                for t in r['detail']['classes'][c+':DG01'].values():
                    x.update({k:t['current'][k] for k in ('wanted','normal','substituted','unmet')})
                for address,order in r['morning']['book'].items():
                    dest,purpose,p,side=address.split('/')
                    if dest==c and p in K and purpose=='household' and side=='buy':
                        x['buy_lines']+=1
                        x['sell_elsewhere']+=any(key!=c and key+'/free/'+p+'/sell' in r['morning']['book'] for key in city)
                for kind,j in moves(r):
                    if j['dest']==c and j['purpose']=='household' and j['pid'] in K:
                        x[kind]+=j['quantity']*K[j['pid']]
                for e in r['npc']:
                    if e.get('side')=='buy' and e['city']==c and e['pid'] in K and e['purpose']=='household':
                        x['merchant']+=e['quantity']*K[e['pid']]
            eq(x['normal']+x['substituted']+x['unmet'],x['wanted'])
            result.append(dict(lo=lo,hi=hi,city=c,**{k:x[k] for k in
                'wanted normal substituted unmet buy_lines sell_elsewhere direct relay background merchant'.split()}))
    write(output,'food',result)


if __name__=='__main__':
    assert __debug__
    path,output=sys.argv[1:3]
    state=load(Path(path))
    tests(state[119])
    write(output,'rated',list(rates().values()))
    balance(state,output)
    process(state,output)
    food(state,output)
    print('stock, recipes and food PASS')
