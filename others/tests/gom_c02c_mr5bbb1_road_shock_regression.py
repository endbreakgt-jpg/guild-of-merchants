"""Compare existing prefixes, then challenge both validators with altered copies."""
import hashlib
import json
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from gom_c02c_mr5bbb1_road_shock_check import read, graph, departure
from gom_c02c_mr5ap_performance_check import check

raw,perf,old = map(Path,sys.argv[1:])
check(perf/'new-A.jsonl',raw/'off.jsonl')
for n,ref in [('DL',old/'DL.jsonl'),('DLB',old/'DLB.jsonl'),('fast',raw/'S1.jsonl')]:
    h,frames = read(raw/(n+'.jsonl'))
    base,rows = read(ref)
    assert len(frames)==(26 if n=='fast' else 8)
    assert h['digest']==base['digest']
    for f,r in zip(frames,rows):
        assert f['day']==r['day'] and f['digest']==r['digest']
        if n=='fast':
            assert f['road']==r['road']
    print(n,'OK')
for name in ('S0','S1'):
    h,frames = read(raw/(name+'.jsonl'))
    states = [h['digest']]+[f['digest'] for f in frames[:10]]
    assert hashlib.sha256(json.dumps(states).encode()).hexdigest() == '39c484000883630f2cfb3f036db62b506668cc44a090c6c989da761fb59ebd95'


def rejects(fn,*args):
    try:
        fn(*args)
    except AssertionError:
        return
    raise AssertionError('accepted altered record')


g = frames[14]['road']['graph']
rejects(graph,g,False)
g['distance']['RE0001']['RE0002'] = 2
rejects(graph,g,True)
for src,dst in [('RE0001','RE0002'),('RE0002','RE0001')]:
    rejects(departure,'YOU',134,src,dict(edge='RT01',dest=dst,days=2),{},True)
with TemporaryDirectory() as directory:
    path = Path(directory)/'altered.jsonl'
    data = (raw/'S1.jsonl').read_text().splitlines()
    for index,part in [(16,0),(next(i for i,r in enumerate(frames,1) if r['background'][1]['jobs']),1)]:
        altered = json.loads(data[index])
        if part==0:
            altered['background'][0]['slots']['RT01']=1
        else:
            altered['background'][1]['jobs'].pop()
        path.write_text('\n'.join(data[:index]+[json.dumps(altered)]+data[index+1:])+'\n')
        script = Path(__file__).with_name('gom_c02c_mr5b1_carrier_check.py')
        result = subprocess.run([sys.executable,'-B',script,path,directory,'45'],capture_output=True)
        assert result.returncode and b'AssertionError' in result.stderr, result.stderr[-300:]
print('tamper rejection OK')
