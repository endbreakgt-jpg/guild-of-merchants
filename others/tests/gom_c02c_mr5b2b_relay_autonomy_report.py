"""Small reproducible economy/contract aggregates; no raw trace is stored in Git."""
import csv
import json
import sys
from collections import Counter
from pathlib import Path
from statistics import median
from gom_c02c_mr5b2b_relay_autonomy_check import audit_records


def read(path):
    return list(map(json.loads,path.open()))


def main(folder,output):
    raw=read(folder/'auto2.jsonl')
    h,*rows,footer=raw
    sample=next(row for row in rows if '44' in row['contracts'])
    p=sample['contracts']['44']
    # Modify one field at a time and also the matching receipt where required.
    edits=[[(p,'eta',p['eta']+1),(sample['receipts']['44'],'eta',p['eta']+1)],
           [(p,'quantity',p['quantity']+1)],
           [(p['cash'],'goods',p['cash']['goods']+1)],
           [(p['jobs'][1],'empty_index',1)],
           [(sample['fleet'][0],'cash',sample['fleet'][0]['cash']+1)],
           [(p['edges'][0],'days',99)],
           [(sample['capacity'],'free',sample['capacity']['free']+1)]]
    for edit in edits:
        originals=[(obj,k,obj[k]) for obj,k,v in edit]
        for obj,k,v in edit: obj[k]=v
        try:
            audit_records('tamper',h,rows,footer)
        except (AssertionError,KeyError,IndexError):
            pass
        else:
            raise AssertionError('tamper not detected: '+edit[0][1])
        finally:
            for obj,k,v in originals: obj[k]=v
    print('tamper rejection 7/7')
    last=rows[-1]
    with output.open('w',newline='') as f:
        writer=csv.writer(f,lineterminator='\n')
        writer.writerow(['parent','product','qty','src','hub','dest','origin','accepted','estimated','delivered','first','second',
                         'first_loaded_days','second_loaded_days','rear_empty_days','rear_wait_days','storage_days','first_travel_G',
                         'second_loaded_travel_G','rear_empty_travel_G','first_reward_G','second_reward_G','first_net_G','second_net_G',
                         'goods_G','storage_paid_G','contract_payer_net_before_product_cost_G'])
        for k,p in last['contracts'].items():
            a,b=p['jobs']
            events=[e for e in last['events'] if str(e['id'])==k]
            deposit=next(e['day'] for e in events if e['event']=='deposit')
            pickup=next(e['day'] for e in events if e['event']=='pickup')
            wait=max(0,deposit-b['hub_eta'])
            storage=p['prepaid_used']+p['extra_paid']
            paid=p['price']['first']+p['price']['second']+storage
            net=p['price']['goods']-paid if p['request']['origin']=='sell' else -p['price']['goods']-paid
            writer.writerow([k,p['pid'],p['quantity'],p['src'],p['hub'],p['dest'],p['request']['origin'],p['day'],p['estimated'],p['delivered'],
                             a['actor'],b['actor'],a['days'],b['days'],b['empty_days'],wait,pickup-deposit,
                             *[round(x,6) for x in (a['spent'],b['spent'],b['empty_spent'],p['price']['first'],p['price']['second'],
                               p['price']['first']-a['spent'],p['price']['second']-b['spent']-b['empty_spent'],p['price']['goods'],storage,net)]])
    info=[e['relay'] for row in rows for e in row['decisions'] if 'relay' in e]
    print('searches',len(info),'candidates',sum(e['candidates'] for e in info),'attempts',sum(e['attempts'] for e in info))
    for field in ('counts','rejected'):
        counts=Counter()
        for e in info: counts.update(e[field])
        print(field,dict(counts))
    for field in ('usec_search','usec_quote'):
        values=[e[field] for e in info]
        print(field,'median',median(values),'max',max(values))
    for name in ('off','auto2'):
        trace=read(folder/(name+'.jsonl'))[1:-1]
        direct=sum(len(e['trip']['jobs']) for r in trace for e in r['arrivals'])
        bg=sum(len(r['received']['jobs']) for r in trace)
        active=max(sum(p['state']!='delivered' for p in r['contracts'].values()) for r in trace)
        print(name,'delivered_direct',direct,'delivered_background',bg,'max_active',active)


if __name__=='__main__':
    main(Path(sys.argv[1]),Path(sys.argv[2]))
