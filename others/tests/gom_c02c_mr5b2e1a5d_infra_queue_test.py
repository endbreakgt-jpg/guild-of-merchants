"""Short equivalence, failure injection and disabled-mode T2. Run from the root."""
import sys
from pathlib import Path
from copy import deepcopy
import hashlib

from gom_c02c_mr5b2e1a5a_infra_audit import compare, legacy, ledger
from gom_c02c_mr5b2e1a5d_infra_queue_audit import clean, read, replay, exclude


def short(d):
    for name in ('omit','s2','s3','s4','s5'):
        mode='I2' if name=='omit' else 'I'+name[-1]
        h,rs,f=read(d,name,8)
        replay(h,rs,8,mode)
        ledger(h,rs,f)
        if mode=='I2':
            with (d/(name+'.jsonl')).open() as a, (d/'I2.jsonl').open() as b:
                for i in range(9):
                    x,y=clean(next(a)),clean(next(b))
                    if not i:
                        x['initial']['launch'].pop('queue',None)
                    assert x==y,i
    assert not exclude(6.25,6.25,6.25,40,40,False)
    assert exclude(6.25,6,4,32,40,True)==['price','funds','capacity','hold']
    for fault in ('duplicate','missing','ticks','reason'):
        bad=deepcopy(rs)
        row=next(x for x in bad if x['bg'] and x['shipment']['jobs'])
        if fault=='duplicate':
            row['shipment']['jobs'].append(row['shipment']['jobs'][0])
        elif fault=='missing':
            row['bg'].popitem()
        elif fault=='ticks':
            row['shipment']['ticks']['RT07']+=1
        else:
            row['shipment']['skipped']['price']+=1
        try:
            replay(h,bad,8,'I5')
        except AssertionError:
            continue
        raise AssertionError(fault)
    print('short + negative PASS')


def metrics(d):
    for name in ('quiet','light'):
        path=d/(name+'.jsonl')
        log=path.with_suffix('.log').read_text()
        assert 'ERROR' not in log and 'autonomy PASS 127' in log
        compare(d/'omit.jsonl',path,8,name=='light')
        with path.open('rb') as stream:
            print(name,path.stat().st_size,hashlib.file_digest(stream,'sha256').hexdigest())
    for mode in ('I2','I3','I4','I5'):
        with (d/(mode+'.jsonl')).open() as long, (d/('s'+mode[-1]+'.jsonl')).open() as short_run:
            for i in range(9):
                a,b=clean(next(long)),clean(next(short_run))
                if mode=='I2' and not i:
                    b['initial']['launch'].pop('queue')
                assert a==b,(mode,i)
        print('prefix PASS',mode)


def regression(d):
    old,new=[d/(k+'101.jsonl') for k in ('old','new')]
    compare(old,new,120)
    for path in (old,new):
        log=path.with_suffix('.log').read_text()
        assert 'ERROR' not in log and 'autonomy PASS 239' in log and '4.3.stable.official.77dcf97d8' in log
        rows=legacy(path,120)
        with path.open('rb') as stream:
            print(path.name,path.stat().st_size,hashlib.file_digest(stream,'sha256').hexdigest(),rows[-1]['digest'])
    print('T2 PASS')


if __name__=='__main__':
    {'short':short,'long':regression,'metrics':metrics}[sys.argv[2]](Path(sys.argv[1]))
