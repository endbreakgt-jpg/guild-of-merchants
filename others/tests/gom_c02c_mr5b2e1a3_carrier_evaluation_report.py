"""Compare audited observations. Supply R0 first. No simulation."""
import sys,json,csv
from pathlib import Path
from collections import Counter,defaultdict
from gom_c02c_mr5b2e1a3_carrier_evaluation_audit import DAYS,city,windows,HOMES,fixed
from gom_c02c_mr5b2e1a3_carrier_evaluation_metrics import *

def total(series):
    out=Counter()
    for item in series:
        out.update(item)
    return out

def pct(n,d):
    if d:
        return 100*n/d


def summarize(label,data,base,tables):
    cells=grid(data['demand'],DAYS,city)
    daily=data['daily']
    for x in daily:
        d=x['day']
        w,u=map(sum,zip(*(cells[d,c] for c in city)))
        flows=total(x['agents'].values())
        tables['daily'].append(dict(mode=label,day=d,wanted=w,unmet=u,fill=fill(w,u),net=sum(x['net'].values()),
            severe=sum(1 for c in city if cells[d,c][0]>0 and fill(*cells[d,c])<50),
            offers=len(x['known']),loaded=flows['loaded'],empty=flows['empty'],pickup=flows['pickup'],
            delivered=sum(x['delivered'].values()),cash=flows['cash']))
    for (lo,hi),period in zip(windows,data['periods'],strict=True):
        assert (lo,hi)==(period['lo'],period['hi'])
        days=range(lo,hi+1)
        segment=daily[lo-120:hi-119]
        def add(name,**values):
            tables[name].append(dict(mode=label,lo=lo,hi=hi,**values))
        keys=[(d,c) for d in days for c in city]
        econ=Counter()
        for c in sorted(city):
            series=[cells[d,c] for d in days]
            rates=[fill(*pair) for pair in series]
            flags=[v is not None and v<50 for v in rates]
            left,best,right=streak(flags)
            w,u=map(sum,zip(*series))
            rate=fill(w,u)
            net=sum(x['net'][c] for x in segment)
            econ.update(wanted=w,unmet=u,net=net,severe=sum(flags),below70=int(rate is not None and rate<70),
                        over7=int(best>7))
            econ['severe_run']=max(econ['severe_run'],best)
            add('cities',city=c,wanted=w,unmet=u,fill=rate,net=net,severe=sum(flags),start_run=left,
                longest=best,end_run=right,gap=period['delivery_gap'][c],
                unmet_gain=sum(base[d,c][1] for d in days)-u)
        close(econ['wanted'],period['counts']['wanted'])
        close(econ['unmet'],period['counts']['unmet'])
        econ['fill']=fill(econ['wanted'],econ['unmet'])
        econ['net_pct']=pct(econ['net'],econ['wanted'])
        for cohort,subset in [('all',keys),('fixed104',[k for k in keys if k in fixed])]:
            comp=compare(base,cells,subset)
            add('changes',cohort=cohort,**comp)
            if cohort=='all':
                close(comp['unmet_gain'],sum(base[k][1] for k in keys)-econ['unmet'])
        if label=='R0':
            ref=Path(__file__).with_name('gom_c02c_mr5b2e1_staple_diagnosis_balance.csv')
            amounts=[float(r['net_eq']) for r in csv.DictReader(ref.open()) if (int(r['lo']),int(r['hi']))==(lo,hi)]
            assert len(amounts)==6
            close(econ['net'],sum(amounts))
        work=total(x['works'] for x in segment)
        offers=opportunities([x['known'] for x in segment])
        products=total(x['delivered'] for x in segment)
        for pid,n in sorted(products.items()):
            add('products',pid=pid,qty=n)
        for i in [*HOMES,'ALL']:
            group=list(HOMES) if i=='ALL' else [i]
            movement=total(x['agents'][j] for x in segment for j in group)
            cash=[sum(x['agents'][j]['cash'] for j in group) for x in segment]
            empty_cost=sum(period['actors'][j]['empty'] for j in group)
            net=sum(period['actors'][j]['completed'] for j in group)
            stats={k:movement[k] for k in ('loaded','empty','pickup','wait','other','used','mixed','pickup_cost')}
            assert sum(stats[k] for k in ('loaded','empty','pickup','wait','other'))==len(group)*len(days)
            stats.update(load_pct=pct(stats['loaded'],len(group)*len(days)),capacity_pct=pct(stats['used'],30*stats['loaded']),
                         empty_cost=empty_cost,completed=net,after_empty=net-empty_cost,minimum=min(cash),final=cash[-1])
            add('carriers',actor=i,**stats)
        counts=period['counts']
        pos={k:counts.get(k,0) for k in ('eligible','none_known','partial','evaluated','paths','adopted','fallback')}
        pos.update(sales([e for e in data['empty'] if lo<=e['day']<=hi]))
        if label in ('R0','R2'):
            pos=dict.fromkeys(pos)
        add('position',**pos)
        t=period['usec']
        add('economy',**econ,input_short=counts['input_short'],**{k:work[k] for k in
            ('output','maintenance_gap','stopped','equipment_zero','input_zero')},**offers,
            delivered=sum(products.values()),loaded=stats['loaded'],empty=stats['empty'],load_pct=stats['load_pct'],
            mixed=stats['mixed'],gap=max(period['delivery_gap'].values()),p50_us=t[0],p95_us=t[1],max_us=t[2])
    for name,fields in [('economy','wanted unmet net severe input_short output maintenance_gap stopped positive zero_days delivered loaded empty mixed'),
                        ('changes','new resolved persistent clear new_qty resolved_qty persistent_gain unmet_gain'),
                        ('carriers','loaded empty wait other pickup used mixed empty_cost pickup_cost completed')]:
        for row in tables[name]:
            if row['mode']!=label or row['hi']-row['lo']!=59:
                continue
            parts=[p for p in tables[name] if p['mode']==label and p['hi']-p['lo']==19 and
                   all(p.get(k)==row.get(k) for k in ('actor','cohort'))]
            assert len(parts)==3
            for k in fields.split():
                close(sum(p[k] for p in parts),row[k])


def export(folder,prefix,labels):
    tables=defaultdict(list)
    data={k:json.loads((folder/(k+'.json')).read_text()) for k in labels}
    base=grid(data['R0']['demand'],DAYS,city)
    for k,v in data.items():
        summarize(k,v,base,tables)
    for label in labels:
        for name,key in [('products','pid'),('cities','city')]:
            for item in {r[key] for r in tables[name] if r['mode']==label}:
                parts=[r for r in tables[name] if r['mode']==label and r[key]==item]
                for field in (['qty'] if name=='products' else ['wanted','unmet','net','severe','unmet_gain']):
                    close(sum(x[field] for x in parts[:-1]),parts[-1][field])
        for row in (x for x in tables['economy'] if x['mode']==label):
            subset=[r for r in tables['daily'] if r['mode']==label and row['lo']<=r['day']<=row['hi']]
            for field in ('wanted','unmet','net','severe','loaded','empty','delivered'):
                close(sum(x[field] for x in subset),row[field])
    for row in tables['economy']:
        if row['mode']=='R0':
            continue
        for ref in (['R0','R1','R2'] if row['mode']=='R3' else ['R0']):
            b=next(x for x in tables['economy'] if x['mode']==ref and x['lo']==row['lo'] and x['hi']==row['hi'])
            delta={k:row[k]-b[k] for k in row if k not in ('lo','hi','mode') and not k.endswith('_us')}
            signal=delta['unmet']<0 or delta['severe']<0 or (delta['loaded']>0 and delta['delivered']>0)
            tables['delta'].append(dict(mode=row['mode'],ref=ref,lo=row['lo'],hi=row['hi'],signal=int(signal),**delta))
    for name,rows in tables.items():
        with open(str(prefix)+'_'+name+'.csv','w') as f:
            writer=csv.DictWriter(f,fieldnames=list(rows[0]),lineterminator='\n')
            writer.writeheader()
            for r in rows:
                writer.writerow({k:round(v,8) if isinstance(v,float) else v for k,v in r.items()})
    return tables


if __name__=='__main__':
    assert __debug__
    export(Path(sys.argv[1]),sys.argv[2],sys.argv[3:])
