"""Attribute lack of direct search without imputing why a carrier moved."""
from gom_c02c_mr5b2e1a1_order_dispatch_audit import *
from gom_c02c_mr5b2e1_staple_diagnosis_supply import save,edges
def coverage(path):
    fc,cal,orders,access,subs,turns,acts=observe(path)
    with open(path) as f:
        h=json.loads(next(f))
    with open(sys.argv[2]+'_dispatch.csv') as f:
        cases=list(csv.DictReader(f))
    out=[]
    for row in cases:
        day=int(row['day'])
        p,dest=row['pid'],row['city']
        linked=[s for s in city if frozenset((s,dest)) in edges and s+'/free/'+p+'/sell' in orders[day][0]]
        allowed=present=ready=still=0
        for actor,area in h['areas'].items():
            eligible=[s for s in linked if s in area and dest in area and min(area[s],area[dest])<3]
            allowed+=bool(eligible)
            t,= [t for t in range(10*day,10*day+9) if turns[t][2]==actor]
            _,_,_,src,moving,_,_,book,_,_=turns[t]
            if src in eligible and not moving:
                present+=1
                if acts[t]['direct']:
                    ready+=1
                    if src+'/free/'+p+'/sell' in book and dest+'/household/'+p+'/buy' in book:
                        still+=1
        stage=row['stage']
        if stage=='no_search':
            stage=('no_area' if not allowed else 'away_or_moving' if not present else
                   'bound' if not ready else 'depleted' if not still else 'other')
        out.append((day,dest,row['cohort'],p,allowed,present,ready,still,stage))
    assert len(out)==617
    save('coverage','day city cohort pid in_area stationary searching both_live stage',out)
    print(Counter(x[-1] for x in out if x[2]=='order_low'))
if __name__=='__main__':
    coverage(sys.argv[1])
