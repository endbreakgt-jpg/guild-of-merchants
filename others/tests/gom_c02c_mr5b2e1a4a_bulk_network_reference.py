"""Compare all independently recoverable #97 R1 columns and all eleven #98 tables."""
from gom_c02c_mr5b2e1a4a_bulk_network_roads import *
from gom_c02c_mr5b2e1a3_carrier_evaluation_report import summarize,grid,DAYS,city
from gom_c02c_mr5b2e1a3_carrier_evaluation_production import breakdown
from gom_c02c_mr5b2e1b1_tool_supply_static import simulate
from gom_c02c_mr5b2e1b1_tool_supply_routes import routes
from gom_c02c_mr5b2e1b1_tool_supply_trace import trace
from gom_c02c_mr5b2e1b1_tool_supply_supply import balance,process,food,rates,reference
from tempfile import TemporaryDirectory

def check(folder,h,rows):
    prefix=Path(__file__).with_name('gom_c02c_mr5b2e1a3_carrier_evaluation_')
    evidence=json.loads((folder/'R1.json').read_text())
    tables=defaultdict(list)
    # R0 daily grid not preserved. Exclude changes and differential fields.
    summarize('R1',evidence,grid(evidence['demand'],DAYS,city),tables)
    tables['production']=list(breakdown(folder,'R1'))
    for name,items in tables.items():
        if name=='changes':
            continue
        old=[x for x in read(str(prefix)+name+'.csv') if x['mode']=='R1']
        assert len(items)==len(old)
        for a,b in zip(items,old):
            for k,v in b.items():
                if k.endswith('_us') or k=='unmet_gain':
                    continue
                u=a.get(k)
                if isinstance(u,(int,float)):
                    assert abs(u-float(v))<1e-7,(name,k,u,v)
                else:
                    assert str(u or '')==v,(name,k,u,v)
        print(name,len(old))
    reference('R1',h,rows)
    state={r['day']:r for r in [h['initial']]+rows}
    old=prefix.with_name('gom_c02c_mr5b2e1b1_tool_supply_')
    with TemporaryDirectory() as tmp:
        out=Path(tmp)/'ref'
        write(out,'rated',list(rates().values()))
        for func in [balance,process,food,routes,simulate]:
            func(state,out)
        trace(state,folder/'R1.jsonl.obs',out)
        files=list(Path(tmp).glob('ref_*.csv'))
        assert len(files)==11
        for f in files:
            assert f.read_bytes()==Path(str(old)+f.name[4:]).read_bytes(),f
        print('PR98 PASS 11')
if __name__=='__main__':
    path=Path(sys.argv[1])
    h,rows,b=data(path)
    check(path.parent,h,rows)
