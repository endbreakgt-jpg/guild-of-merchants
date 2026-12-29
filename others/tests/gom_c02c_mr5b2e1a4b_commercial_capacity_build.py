from gom_c02c_mr5b2e1a4b_commercial_capacity_audit import audit as crosscheck
from gom_c02c_mr5b2e1a4b_commercial_capacity_cart import *
from gom_c02c_mr5b2e1a4b_commercial_capacity_test import test

def verify(h,rows,turns,bg):
    for day in range(120,180):
        assert {i for d,i in turns if d==day}=={a['id'] for a in rows[day-120]['fleet']}
    assert sum(IRON in r['morning']['book'] and any(k.endswith('/PR053/sell') for k in r['morning']['book']) for r in rows)==58
    assert not any(Y+'/free/PR053/sell' in r['morning']['book'] for r in rows)
    assert not any(j['pid']=='PR053' and j['dest']==Z for r in rows for j in r['received']['jobs'])
    assert sum(j['quantity'] for r in rows for j in r['received']['jobs'] if j['pid']=='PR053' and j['dest']==Y)==2
    assert all(j['departure_day'] in bg for r in rows for j in r['shipment']['jobs'] if j['pid'] in focus)
    assert split({'PR053':1,'PR024':2},P)==('mixed',5,4)
    assert [d for d in range(139,142) if 139<=d<141]==[139,140]
    assert len(turns)==540
    print('snapshots PASS')

def build(h,r,e,t,b,out,bulk,engine,root,d):
    actual(h,r,out,bulk)
    coal(e,t,r,out)
    risk(e,b,r,out,bulk)
    carts(e,t,b,r,out,engine,root)
    crosscheck(Path(d)/"R1.jsonl.board",r,e,t,out)

if __name__=='__main__':
    assert __debug__
    test()
    d,out,engine,root=sys.argv[1:5]
    bulk=P
    if len(sys.argv)>5:
        bulk=sys.argv[5].split(',')
        assert set(bulk)<=S.keys()
    h,rows=original(Path(d)/'R1.jsonl')
    e,t,b=views(Path(d)/'snap.jsonl.view',h)
    verify(h,rows,t,b)
    before=hashlib.sha256(json.dumps([t[k] for k in sorted(t)]+list(b.values())).encode()).digest()
    build(h,rows,e,t,b,out,bulk,engine,root,d)
    assert before==hashlib.sha256(json.dumps([t[k] for k in sorted(t)]+list(b.values())).encode()).digest()
    with tempfile.TemporaryDirectory() as tmp:
        build(h,rows,e,t,b,Path(tmp)/"x",bulk,engine,root,d)
        files=list(Path(tmp).glob('x_*.csv'))
        for f in files:
            assert f.read_bytes()==Path(out+f.name[1:]).read_bytes(),f
        print('identical',len(files))
