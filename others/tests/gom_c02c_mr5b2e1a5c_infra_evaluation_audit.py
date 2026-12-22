"""Run from repository root. Arguments: raw directory, I0/I1/I2 or test."""
import csv
import hashlib
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path

import gom_c02c_mr5b2e1a5a_infra_audit as audit
import gom_c02c_mr5b2e1a5a_infra_report as report
from gom_c02c_mr5b2e1a3_carrier_evaluation_metrics import close

PREFIX = Path(__file__).with_name(Path(__file__).stem[:-5])
MODES = {'I0': ('legacy', 'leg101'), 'I1': ('adjacent8', 'adj101'), 'I2': ('infra8', 'infra102')}


def save(name, rows):
    rows = list(rows)
    fields = dict.fromkeys(k for row in rows for k in row)
    with Path(str(PREFIX)+name+'.csv').open('w', newline='') as f:
        writer = csv.DictWriter(f, fields, lineterminator='\n', restval=0)
        writer.writeheader()
        writer.writerows(rows)


class Escrow:
    def __init__(self):
        self.jobs = {}
        self.paid = {}
        self.open = {}
        self.balance = Counter()

    def step(self, day, sent, arrived, pending, reservations):
        for j in sent:
            key = j['job_id']
            assert key not in self.jobs and j['departure_day'] == day-1
            close(j['goods'], j['ask']*j['quantity'])
            self.jobs[key] = self.open[key] = j
            self.balance[j['src']] += j['goods']
        for j in arrived:
            key = j['job_id']
            assert key in self.open and day == j['eta']
            original = self.open.pop(key)
            for field in ('src','dest','pid','quantity','goods','departure_day'):
                assert original[field] == j[field]
            self.paid[key] = day
            self.balance[j['src']] -= j['goods']
        assert set(self.open) == set(map(int,pending))
        by_city = Counter()
        for k,j in pending.items():
            ticket = reservations[k]
            assert (ticket['remaining'],ticket['eta'],ticket['city'],ticket['pid']) == (
                j['quantity'],j['eta'],j['dest'],j['pid'])
            close(j['reserved_goods'],self.open[int(k)]['goods'])
            by_city[j['src']] += j['reserved_goods']
        for c in self.balance:
            close(self.balance[c],by_city[c])
        return by_city


def immediate(cash, held, freight):
    adjusted = {c:x+held[c] for c,x in cash.items()}
    close(sum(adjusted.values())+freight, sum(cash.values())+sum(held.values())+freight)
    return adjusted


def test():
    jobs = [dict(job_id=i,quantity=1,goods=6,ask=6,departure_day=119,src='A',dest='B',
                 pid='coal',eta=121+i//2,reserved_goods=6,contract=1) for i in (1,2,3)]
    def check(bad=''):
        ledger = Escrow()
        for d,arrivals,rest,delta in [(120,[],jobs,18),(121,jobs[:1],jobs[1:],12),(122,jobs[1:],[],0)]:
            if d==121 and bad=='double':
                arrivals *= 2
            pending = {str(j['job_id']):dict(j,state='waiting') for j in rest}
            tickets = {k:dict(j,remaining=1,city='B') for k,j in pending.items()}
            if d==121 and bad=='missing':
                pending.clear()
            if d==121 and bad=='ticket':
                tickets['2']['remaining']=2
            held = ledger.step(d,jobs if d==120 else [],arrivals,pending,tickets)
            assert immediate({'A':30-delta},held,2)['A']==30 and held['A']==delta
            if d==121:
                assert len(ledger.open)==2
    check()
    for bad in ('double','missing','ticket'):
        try:
            check(bad)
        except AssertionError:
            continue
        raise AssertionError(bad)
    print('split 18/12/0, negative PASS')


def clean(line):
    r = json.loads(line,object_hook=lambda x:{k:v for k,v in x.items() if k not in audit.prior.OMIT-{'elapsed'}})
    if 'detail' in r:
        r['detail'].pop('elapsed',None)
    return r


def verify(folder,label):
    mode,ref = MODES[label]
    file = folder/(label+'.jsonl')
    short = folder/(ref+'.jsonl')
    failed=False
    for path,n in [(file,60),(short,8)]:
        log = path.with_suffix('.log').read_text()
        errors=[line for line in log.splitlines() if 'ERROR' in line]
        if label=='I2' and path==file and errors:
            assert errors==["SCRIPT ERROR: Invalid access to property or key '84' on a base object of type 'Dictionary'."]
            assert 'at: _supplied (res://scripts/mr5b_infra.gd:88)' in log
            failed=True
            print('RUNTIME FAIL I2 Day143',errors)
        else:
            assert not errors
        assert 'autonomy PASS '+str(119+n) in log and '4.3.stable.official.77dcf97d8' in log
    with file.open() as a,short.open() as b:
        for i in range(9):
            assert clean(next(a))==clean(next(b)),i
        assert json.loads(next(b))==dict(complete=True,day=127,rng=197902706)
        assert not b.readline()
    with file.open() as f:
        h=json.loads(next(f))
    assert h['schema']==1 and h['seed']==40401 and not h['initial']['bg']
    assert h['master']['fingerprint']=='54073151a0c8e7370d060a405ea25db6dc1115ea89e16abfbd5e52f426dc8eb2'
    assert h['geo']=='a5d48411797cbb954e765ad8d50e1a61421dee33d68eb68caa5b17c0c9c44e55'
    rows=(audit.infra if label=='I2' else audit.legacy)(file,60)
    if failed:
        # Verify the actual delivery and intersection with active infrastructure bids.
        r=rows[143-120]
        assert r['contracts']['84']['delivered']==143
        keys={r['contracts']['84']['buy']}
        keys.update(j['buy'] for j in r['received']['jobs'])
        keys.update(j['buy'] for a in r['arrivals'] for j in a['trip']['jobs'])
        keys.update(e['key'] for e in r['npc'] if e.get('side')=='buy')
        assert not any(k in r['book'] and k.split('/')[2] in audit.goods for k in keys)
    daily=list(report.records(file,mode,60))
    with Path(report.__file__.replace('_report.py','_daily.csv')).open() as f:
        saved=[x for x in csv.DictReader(f) if x['mode']==mode]
    for x,y in zip(saved,daily[:8],strict=True):
        for k,v in x.items():
            if k not in ('mode','us','logistics_us'):
                if v:
                    close(float(v),y[k])
                else:
                    assert y[k] is None
    ledger=Escrow()
    count=0
    for r,t in zip(rows,daily,strict=True):
        sent=r['shipment']['jobs']
        if label!='I0':
            assert all(j['pid'] in audit.goods for j in sent)
        count+=t['sent']-t['arrived']
        assert count==t['pending']==sum(j['quantity'] for j in r['bg'].values() if j['state']=='transit')+t['waiting']
        held=ledger.step(r['day'],sent,r['received']['jobs'],r['bg'],r['receipts'])
        close(sum(held.values()),t['held_goods'])
        immediate(r['funds']['private'],held,t['held_fee'])
    for path in (file,short):
        with path.open('rb') as f:
            print(path.name,path.stat().st_size,hashlib.file_digest(f,'sha256').hexdigest())
    print('LEDGER PASS',label,rows[-1]['digest'],197902706,report.summary(daily))
    save(label+'_daily',daily)
    if failed:
        raise SystemExit(2)  # ledger is usable for diagnosis only


if __name__=='__main__':
    if sys.argv[1]=='test':
        test()
    else:
        verify(Path(sys.argv[1]),sys.argv[2])
