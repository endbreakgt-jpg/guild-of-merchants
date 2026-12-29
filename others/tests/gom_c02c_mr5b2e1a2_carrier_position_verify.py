import json,sys,hashlib
from pathlib import Path
from gom_c02c_mr5b2e1a2_carrier_position_check import MODES,compare,OMIT
from gom_c02c_mr5b2e1a2_carrier_position_report import generate
from gom_c02c_mr5b2e1a1_order_dispatch_audit import observe
from gom_c02c_mr5b2d_logistics_evaluation_check import days
from gom_c02c_mr5b2a_relay_foundation_check import physical


def invalid(fn,*args):
    try:
        fn(*args)
    except AssertionError:
        return
    raise AssertionError('corrupt sample accepted')


def digest(file):
    with file.open('rb') as f:
        return hashlib.file_digest(f,'sha256').hexdigest()


def reference(d,src):
    assert digest(src)=='7e6447ff3002eb34c42544c9a1e7e8bf1935133ca52a848c1c1f1cabc7b4344b'
    assert digest(Path(str(src)+'.obs'))=='cee7d7ff1e1153e4d0599161fc6a4d13aa33f9801c6a078ffd1ad341b94bb2f9'
    def strip(obj):
        return {k:v for k,v in obj.items() if k not in OMIT and k!='launch'}
    with (d/'R0.jsonl').open() as current,src.open() as old:
        for _ in range(9):
            assert json.loads(next(current),object_hook=strip)==json.loads(next(old),object_hook=strip)
    print('#95 hashes and initial + 8 days PASS')


def verify(d):
    compare(d/'R1.jsonl',d/'detail.jsonl',8,{'detail','staple','launch','schema','homes','profit'})
    observe(d/'R1.jsonl',8)
    for k,mode in enumerate(MODES):
        path=d/f'R{k}.jsonl'
        rebuilt=generate(path,mode,8)
        rebuilt['sha256']=digest(path)
        assert (d/'a'/f'R{k}.json').read_text()==json.dumps(rebuilt,sort_keys=True,allow_nan=False)+'\n'
    h,*rows,f=map(json.loads,(d/'R1.jsonl').open())
    invalid(days,rows[1:],8)
    invalid(days,rows[:1]+rows[:-1],8)
    invalid(physical,dict(rows[0],funds=dict(rows[0]['funds'],player=501)))
    booked=next(r for r in rows if r['receipts'])
    invalid(physical,dict(booked,receipts={}))
    print('regeneration, missing day, duplicate day, altered cash and receipts PASS')


if __name__=='__main__':
    assert __debug__
    folder=Path(sys.argv[1])
    if len(sys.argv)>2:
        reference(folder,Path(sys.argv[2]))
    verify(folder)
