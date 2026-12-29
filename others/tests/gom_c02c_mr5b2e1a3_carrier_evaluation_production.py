"""Decompose recorded quantities only. No orders, allocations or policy reruns."""
import csv,hashlib,json,sys
from pathlib import Path
from collections import Counter,defaultdict
from gom_c02c_mr5b2e1a3_carrier_evaluation_audit import K,windows,DAYS,close


def breakdown(folder,label):
    evidence=json.loads((folder/(label+'.json')).read_text())
    digest=hashlib.sha256()
    out=defaultdict(Counter)
    with (folder/(label+'.jsonl')).open('rb') as stream:
        digest.update(next(stream))
        for d in DAYS:
            line=next(stream)
            digest.update(line)
            row=json.loads(line)
            assert row['day']==d
            ind=row['detail']['industry']
            parts=defaultdict(Counter)
            for site,v in ind['base'].items():
                if site.endswith(':B_GRAIN'):
                    tool=ind['maintenance'][site+':PR057:maintenance']
                    close(v['equipment'],0.5+0.5*tool['fulfillment'])
                    close(v['equipment'],v['rate'])
                    parts['grain_tool','PR057'].update(sites=1,started=int(tool['cycle_started']),
                        reduced=int(v['equipment']<1-1e-9),floor=int(v['equipment']<=0.5+1e-9),
                        consumed=tool['used'],expired=tool['expired'])
                for p,q in v['outputs'].items():
                    if p in K:
                        n=v['nominal_outputs'][p]
                        parts['base',p].update(rated=n,equipped=n*v['equipment'],actual=q)
            for v in ind['recipes'].values():
                p=v['product_id']
                close(v['nominal']*v['equipment'],v['desired'])
                close(v['desired']*v['input_fraction'],v['output'])
                stopped=v['nominal']>0 and v['output']<=1e-9
                if p in K:
                    parts['recipe',p].update(rated=v['nominal'],equipped=v['desired'],actual=v['output'])
                for pid,claim in v['inputs'].items():
                    parts['input',pid].update(wanted=claim['desired'],unmet=claim['unmet'],
                        zero_links=int(stopped and claim['desired']>0 and claim['allocated']<=1e-9))
            for key,claim in ind['maintenance'].items():
                parts['maintenance',key.split(':')[2]].update(wanted=claim['desired'],unmet=claim['unmet'])
            for p,k in K.items():
                gross=parts['base',p]['actual']+parts['recipe',p]['actual']
                logged=sum(x[p]['base_output']+x[p]['processing_output'] for x in row['flows'].values() if p in x)
                close(gross,logged)
            for lo,hi in windows:
                if lo<=d<=hi:
                    for (kind,p),c in parts.items():
                        out[lo,hi,kind,p].update(c)
        digest.update(next(stream))
        assert not stream.read() and digest.hexdigest()==evidence['sha']
    for (lo,hi,kind,p),c in sorted(out.items()):
        if hi-lo==59:
            for k in c:
                close(c[k],sum(out[a,b,kind,p][k] for a,b in windows[:3]))
        rec=dict(mode=label,lo=lo,hi=hi,kind=kind,pid=p)
        if kind=='grain_tool':
            rec.update(c)
        elif kind in ('input','maintenance'):
            rec.update({k:c[k] for k in ('wanted','unmet')})
            if kind=='input':
                rec['zero_links']=c['zero_links']
        elif c['rated']:
            rec.update({k:c[k]*K[p] for k in ('rated','equipped','actual')})
        else:
            continue
        yield rec


if __name__=='__main__':
    assert __debug__
    with open(sys.argv[2]+'_production.csv','w') as f:
        writer=csv.DictWriter(f,fieldnames='mode lo hi kind pid rated equipped actual wanted unmet zero_links sites started reduced floor consumed expired'.split(),lineterminator='\n')
        writer.writeheader()
        for label in sys.argv[3:]:
            for record in breakdown(Path(sys.argv[1]),label):
                writer.writerow({k:round(v,8) if isinstance(v,float) else v for k,v in record.items()})
