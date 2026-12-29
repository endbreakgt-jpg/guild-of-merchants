"""Small artificial log with a visit, departure and two arrival snapshots."""
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from gom_c02c_mr5bba_scale_trace import trace

key = 'B/household/P/buy'
other = 'B/business/P/buy'
funds = {'private':{'B':100},'public':{'B':100}}


def run(filename, variant):
    opening = {key:[1,3,10,119]}
    plan = {'cart':[dict(key='A/free/P/sell',target=key,count=3,bid=10)],
            'arrival':121,'source':['visit',119,119]}
    bought = dict(key='A/free/P/sell',gross=12,quantity=3)
    move = dict(edge='road',dest='B',days=1,total=2,cargo={'P':3})
    sale = dict(pid='P',key=other,day=121,city='B',id=4,quantity=1,tax=.3,price=10,
                fifo=[dict(day=120,city='A',quantity=1)])
    start = dict(day=119,book=opening)
    loaded = dict(day=120,book={key:[1,2,10,119]},events=[],plan={},funds=funds)
    arrival = dict(day=121,events=[bought,move],plan=plan,npc=[],
                   morning={'book':{key:[1,1,9,119]}},book={key:[2,1,8,121],other:[4,1,10,121]},funds=funds)
    last = dict(day=122,events=[sale],plan={})
    if variant=='same':
        arrival['book'][key][0]=1
    if variant=='unbought':
        arrival['events']=[move]
    if variant=='failed':
        arrival['events']=[bought]
    if variant=='left':
        move['cargo']={}
    if variant=='transit':
        move['days']=3
        plan['arrival']=123
    if variant=='censored':
        move['days']=2
        plan['arrival']=122
        last.update(book={},morning={'book':{}},funds=funds,npc=[],events=[])
    records = [dict(initial=start),loaded,arrival,last,dict(complete=True,day=122)]
    filename.write_text(''.join(json.dumps(r)+'\n' for r in records))
    return trace(filename)[0]


with TemporaryDirectory() as directory:
    file=Path(directory)/'case.jsonl'
    for status in ['unbought','failed','left','transit','censored']:
        assert run(file,status)['status']==status
    r=run(file,'replacement')
    assert r['stale']==r['loss_before']==r['loss_npc']==1
    assert r['other_id']==r['lower']==r['sold']==r['other_use']==1 and r['post_funded']==2
    assert run(file,'same')['post_same']==1
    print('opportunity fixtures OK')
