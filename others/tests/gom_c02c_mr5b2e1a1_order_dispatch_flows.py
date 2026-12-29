from gom_c02c_mr5b2e1a1_order_dispatch_audit import *
from gom_c02c_mr5b2e1_staple_diagnosis_supply import save
def flows(path):
    with open(path) as f:
        h,*rows,last=map(json.loads,f)
    days(rows,60)
    assert last['complete']
    result=defaultdict(Counter)
    starts={}
    delivered=set()
    def count(d,mode,c,p,u,n,event):
        if p not in K:
            return
        for w in (120+(d-120)//20*20,0):
            result[w,mode,'life' if u=='household' else 'industry' if u.startswith('industry:') else u][event]+=n*K[p]
    def job(j,mode,d,event):
        if j['pid'] not in K:
            return
        if event=='start':
            unique(starts,j['job_id'],(mode,j))
        else:
            assert j['job_id'] in starts and j['job_id'] not in delivered
            delivered.add(j['job_id'])
        count(d,mode,j['dest'],j['pid'],j['purpose'],j['quantity'],event)
    for r in rows:
        d=r['day']
        for j in r['shipment']['jobs']:
            job(j,'background',d,'start')
        for j in r['received']['jobs']:
            job(j,'background',d,'arrive')
        for e in r['npc']:
            for j in e.get('trip',{}).get('jobs',[]):
                job(j,'direct',d,'start')
            if e.get('side')=='buy':
                count(d,'profit',e['city'],e['pid'],e['purpose'],e['quantity'],'arrive')
        for e in r['arrivals']:
            for j in e['trip']['jobs']:
                job(j,'direct',d,'arrive')
        for j in r['contracts'].values():
            if j['day']==d:
                job(j,'relay',d,'start')
            if j.get('delivered')==d:
                job(j,'relay',d,'arrive')
    for i,(mode,j) in starts.items():
        if i not in delivered:
            count(179,mode,j['dest'],j['pid'],j['purpose'],j['quantity'],'wip')
    for (w,m,u),a in result.items():
        if w==0 and m!='profit':
            eq(a['start'],a['arrive']+a['wip'])
    save('flows','start mode use booked arrived wip179',[(*k,v['start'] if k[1]!='profit' else None,v['arrive'],v['wip'] if k[0]==0 and k[1]!='profit' else None) for k,v in sorted(result.items())])
if __name__=='__main__':
    flows(sys.argv[1])
