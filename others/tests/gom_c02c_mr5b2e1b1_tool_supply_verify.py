"""Rebuild all CSVs independently of saved summaries from this PR."""
from gom_c02c_mr5b2e1b1_tool_supply_static import simulate
from gom_c02c_mr5b2e1b1_tool_supply_routes import routes
from gom_c02c_mr5b2e1b1_tool_supply_trace import trace
from gom_c02c_mr5b2e1b1_tool_supply_supply import *
from tempfile import TemporaryDirectory

assert __debug__
state=load(Path(sys.argv[1]))
with TemporaryDirectory() as tmp:
    dest=Path(tmp)/'out'
    write(dest,'rated',list(rates().values()))
    balance(state,dest)
    process(state,dest)
    food(state,dest)
    routes(state,dest)
    simulate(state,dest)
    trace(state,Path(sys.argv[2]),dest)
    for p in sorted(Path(tmp).glob('out_*.csv')):
        assert p.read_bytes()==Path(sys.argv[3]+p.name[3:]).read_bytes(),p.name
        print(p.name,'identical')
