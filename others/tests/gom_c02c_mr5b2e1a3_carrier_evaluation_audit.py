"""python3 -B ..._audit.py RAW_DIRECTORY R0   (also R1/R2/R3)."""
import csv,json,sys,hashlib
from pathlib import Path
from collections import defaultdict,Counter
from gom_c02c_mr5b2e1a2_carrier_position_report import summarize,fixed,prior_short,source,opportunity
from gom_c02c_mr5b2e1a2_carrier_position_check import check,HOMES,MODES,PREFIX
from gom_c02c_mr5b2e1_staple_diagnosis_supply import K,city,windows
from gom_c02c_mr5b2e1a3_carrier_evaluation_metrics import close,grid,motion,sales

ROOT=Path(__file__).parent
DAYS=range(120,180)
def reference(label,h,rows):
    assert h['master']['fingerprint']=='54073151a0c8e7370d060a405ea25db6dc1115ea89e16abfbd5e52f426dc8eb2'
    assert h['geo']=='a5d48411797cbb954e765ad8d50e1a61421dee33d68eb68caa5b17c0c9c44e55'
    short=summarize(h,rows[:8])['periods'][0]
    actual=dict(short['counts'],lo=120,hi=127,**short['conversion']['reposition'])
    ref=next(r for r in csv.DictReader((ROOT/(PREFIX+'_short.csv')).open()) if r['mode']==label)
    for k,v in ref.items():
        if k=='mode' or k.endswith('_us'):
            continue
        if v:
            close(float(v),actual.get(k,0))
        else:
            assert actual[k] is None
    if label in ('R2','R3'):
        group=h['initial']['launch']['placement']
        saved=list(csv.DictReader((ROOT/(PREFIX+'_starts.csv')).open()))
        assert len(saved)==47
        for x in saved:
            i=x['actor']
            r=next(r for r in group['scores'][i]['rows'] if r['city']==x['city'])
            assert all(str(v)==x[k] for k,v in r.items())
            assert int(x['selected'])==(group['starts'][i]==r['city'])
            assert int(x['exhausted'])==group['scores'][i]['duplicate_core_exhausted']
    print('reference PASS',label)


def daily(h,rows):
    prev=h['initial']
    out=[]
    for r in rows:
        d=r['day']
        net=Counter()
        for c,items in r['flows'].items():
            for p,k in K.items():
                f=items.get(p,Counter())
                net[c]+=k*(f['base_output']+f['processing_output']-sum(f[j+'_used'] for j in
                    ('maintenance','supplement','business','public'))-f['processing_input'])
        ind=r['detail']['industry']
        works=Counter()
        for recipe in ind['recipes'].values():
            works['output']+=recipe['output']
            if recipe['nominal']>0 and recipe['output']<=1e-9:
                works['stopped']+=1
                works['equipment_zero']+=int(recipe['equipment']<=1e-9)
                works['input_zero']+=int(recipe['desired']>0 and recipe['input_fraction']<=1e-9)
        works['maintenance_gap']=sum(x['unmet'] for x in ind['maintenance'].values())
        public=r['detail']['public']
        known={}
        for dest,(note,tax,fares) in public['remote'].items():
            picks=opportunity(d,r['player']['cash'],public['local'],note,tax,fares)
            for pid,item in (picks or {}).items():
                if item and item[0]>0:
                    known[dest+'/'+pid]=item[2]
        relay={j['actor']:p for p in r['contracts'].values() for j in p['jobs'] if not j['done']}
        reasons={x['actor']:x['reason'] for x in r['decisions']}
        agents={}
        for a in r['fleet']:
            i=a['id']
            if i not in HOMES:
                continue
            kind,load=motion(a,relay,reasons[i],d)
            assert 0<=load<=a['cap']==30
            agents[i]=Counter({kind:1,'used':load,'cash':a['cash']})
        for e in r['npc']:
            if 'trip' in e:
                agents[e['actor']]['mixed']+=int(len(e['trip']['jobs'])>1)
        delivered=Counter()
        for e in r['arrivals']:
            for j in e['trip']['jobs']:
                delivered[j['pid']]+=j['quantity']
        for e in r['events'][len(prev['events']):]:
            p=r['contracts'][str(e['id'])]
            rear=p['jobs'][1]
            if e['event']=='deliver':
                delivered[p['pid']]+=p['quantity']
            if e['event']=='empty_depart' or (e['event']=='accept' and rear.get('empty_edges')):
                agents[rear['actor']]['pickup_cost']+=rear['empty_edges'][e['rear_index']]['total']
        out.append(dict(day=d,net=net,works=works,known=known,agents=agents,delivered=delivered))
        prev=r
    return out


def extract(label,h,rows):
    reference(label,h,rows)
    data=summarize(h,rows)
    demand=grid(data['demand'],DAYS,city)
    if label=='R0':
        assert {k for k,x in demand.items() if x[1]>1e-9}==prior_short
        for x in csv.DictReader(source.open()):
            w,u=demand[int(x['day']),x['city']]
            close(w,float(x['wanted']))
            close(u,float(x['unmet']))
        print('#95 620/1440 and 104 checked')
    slices=daily(h,rows)
    assert len(slices)==60
    assert sum(len(x['agents']) for x in slices)==360
    data['daily']=slices
    for p in data['periods']:
        lo,hi=p['lo'],p['hi']
        part=slices[lo-120:hi-119]
        close(sum(len(x['known']) for x in part),p['counts'].get('offers',0))
        close(sum(demand[d,c][1] for d in range(lo,hi+1) for c in city),p['counts']['unmet'])
        events=[e for e in data['empty'] if lo<=e['day']<=hi]
        t=sales(events)
        assert t['back']+t['third']==p['counts'].get('adopted',0)
        for key in ('hit','moving','miss','censored'):
            assert t[key]==p['conversion']['reposition'][key]
    return data


if __name__=='__main__':
    assert __debug__
    folder,label=Path(sys.argv[1]),sys.argv[2]
    path=folder/(label+'.jsonl')
    log=path.with_suffix('.log').read_text()
    assert 'ERROR' not in log and 'autonomy PASS 179' in log and '4.3.stable.official.77dcf97d8' in log
    h,rows=check(path,60,MODES[int(label[1])])
    data=extract(label,h,rows)
    def stable(obj):
        return json.dumps(obj,sort_keys=True,allow_nan=False)
    assert stable(data)==stable(extract(label,h,rows))
    data['sha']=hashlib.file_digest(path.open('rb'),'sha256').hexdigest()
    print('PASS',path.stat().st_size,data['sha'],data['periods'][-1]['counts'])
    path.with_suffix('.json').write_text(stable(data))
