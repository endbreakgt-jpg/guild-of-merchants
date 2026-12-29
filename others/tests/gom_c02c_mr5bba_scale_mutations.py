"""Run against the audited 10-day 0.025 sample, in an isolated temporary directory."""
import hashlib
import json
import subprocess
import sys
import tempfile
from copy import deepcopy
from pathlib import Path

source = list(map(json.loads,Path(sys.argv[1]).open()))
checker = Path('others/tests/gom_c02c_mr5b1_carrier_check.py')
with tempfile.TemporaryDirectory() as folder:
    path = Path(folder)/'sample.jsonl'
    for test in ['control','factor','slots','balance','day','id','ask','cash']:
        data = deepcopy(source)
        f = next(r for r in data[1:] if r['background'][0]['jobs'])
        job = f['background'][0]['jobs'][0]
        if test=='factor':
            data[0].update(scale='0.05', scale_hash=hashlib.sha256(b'0.05').hexdigest())
        elif test=='slots':
            f['background'][0]['slots'][job['route']] += 1
        elif test=='balance':
            data[-2]['background'][2].clear()
        elif test=='day':
            job['departure_day'] += 1
        elif test=='id':
            job['buy_id'] += 1
        elif test=='ask':
            job['ask'] += 1
        elif test=='cash':
            f['funds']['private'][job['src']] += 1
        path.write_text(''.join(json.dumps(row)+'\n' for row in data))
        result = subprocess.run([sys.executable,checker,path,folder,'10'],capture_output=True,text=True)
        if test=='control':
            assert result.returncode==0,result.stderr
        else:
            assert result.returncode and 'AssertionError' in result.stderr,test
        print(test,'OK')
