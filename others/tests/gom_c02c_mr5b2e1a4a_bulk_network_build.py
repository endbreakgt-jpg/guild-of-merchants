"""Usage: python3 -B ..._build.py RAW/R1.jsonl PREFIX"""
from gom_c02c_mr5b2e1a4a_bulk_network_flow import *
from gom_c02c_mr5b2e1a4a_bulk_network_reference import check
from gom_c02c_mr5b2e1a4a_bulk_network_static import test,run
from tempfile import TemporaryDirectory
import hashlib
def sources(h,items,events,out):
    from gom_c02c_mr5b2e1a4a_bulk_network_static import paths
    shortest=paths(C,E)
    rows=[]
    for p in P:
        output={c:sum(x['made'] for x in items[c,p]) for c in C}
        for c in C:
            supply=sorted((shortest[a,c][0][0],a) for a in C if output[a]>0 and a!=c)
            actual=Counter()
            for e in events:
                if e['dest']==c and e['pid']==p and e['mode'] in ('direct','background','relay'):
                    actual[e['src']]+=e['qty']
            seq=items[c,p]
            eq(sum(actual.values()),sum(x['arr']-x['merchant'] for x in seq))
            rows.append(dict(pid=p,city=c,local=output[c],
                producers=' '.join(a+'/'+str(d) for d,a in supply),
                received=' '.join(a+'/'+str(n)+'/'+str(shortest[a,c][0][0]) for a,n in actual.most_common()),
                merchant=sum(x['merchant'] for x in seq),
                initial_order=int(any(k.startswith(c+'/') and k.endswith('/'+p+'/buy') for k in h['initial']['book'])),
                missing_order=sum(x['request']>1e-9 and x['buy']==0 for x in seq),
                exhausted=sum(x['request']>1e-9 and x['stock']<1e-9 for x in seq)))
    write(out,'sources',rows)


def build(h,r,b,out):
    audit(r,b,out)
    items,events=collect(h,r,b)
    report(h,r,items,events,out)
    sources(h,items,events,out)
    run(out)

if __name__=='__main__':
    assert __debug__
    local()
    tests()
    test()
    file=Path(sys.argv[1])
    assert hashlib.file_digest(file.open('rb'),'sha256').hexdigest()==json.loads(file.with_suffix('.json').read_text())['sha']
    h,r,b=data(file)
    check(file.parent,h,r)
    build(h,r,b,sys.argv[2])
    with TemporaryDirectory() as tmp:
        h,r,b=data(file)
        build(h,r,b,Path(tmp)/'out')
        for f in Path(tmp).glob('out_*.csv'):
            assert f.read_bytes()==Path(sys.argv[2]+f.name[3:]).read_bytes()
        print('identical',len(list(Path(tmp).glob('out_*.csv'))))
