"""Small review tables only. Keep full input and per-turn JSON outside git."""
import csv,json,sys
from pathlib import Path

def write(path,rows):
    with path.open('w') as out:
        writer=csv.DictWriter(out,fieldnames=list(rows[0]),lineterminator='\n')
        writer.writeheader()
        writer.writerows(rows)

folder=Path(sys.argv[1])
prefix=sys.argv[2]
score=[]
moves=[]
summary=[]
for label in ('R0','R1','R2','R3'):
    data=json.loads((folder/(label+'.json')).read_text())
    if label=='R2':
        placement=data['placement']
        for i,group in placement['scores'].items():
            for r in group['rows']:
                score.append(dict(actor=i,**r,selected=int(r['city']==placement['starts'][i]),
                                  exhausted=int(group['duplicate_core_exhausted'])))
    for p in data['periods']:
        x=dict(mode=label,lo=p['lo'],hi=p['hi'])
        for k in ('eligible paths evaluated none_known partial no_match price reward capacity cash loss '
                  'adopted fallback empty empty_cost loaded mixed wanted unmet short fixed fixed_short outside_short new_short resolved '
                  'max_run input_short known offers').split():
            x[k]=round(p['counts'].get(k,0),7)
        for key,v in p['conversion']['reposition'].items():
            x[key]=v
        for key,v in zip(('median_us','p95_us','max_us'),p['usec']):
            x[key]=v
        summary.append(x)
    for e in data['empty']:
        b=e['forecast']
        if b:
            moves.append(dict(mode=label,actor=e['actor'],day=e['day'],x=e['src'],y=e['dest'],z=b['z'],
                              eta=e['eta'],paid=e['cost'],expected_net=round(b['net'],6),
                              forecast_ids=' '.join(f"{j['sell_id']}/{j['buy_id']}" for j in b['cart']),
                              opening_ids=e['opening_ids'],same_ids=e['first_same_ids'],reverse=e['reverse'],
                              next_empty=e['next_empty'],outcome=e['outcome'],
                              jobs=' '.join(f"{d}/{kind}/{job}" for d,kind,ids in e['booked'] for job in ids)))
write(Path(prefix+'_starts.csv'),score)
write(Path(prefix+'_short.csv'),summary)
write(Path(prefix+'_moves.csv'),moves)
