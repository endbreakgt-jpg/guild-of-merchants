from gom_c02c_mr5b2e1a3_carrier_evaluation_metrics import *


def reject(fn,*args):
    try:
        fn(*args)
    except AssertionError:
        return
    raise AssertionError('invalid input accepted')


assert __debug__
days=list(range(120,180))
sequence=[fill(2,2) if 136<=d<=143 else fill(2,1) for d in days]
flags=[v is not None and v<50 for v in sequence]
assert streak(flags)==(0,8,0) and streak(flags[:20])==(0,4,4) and streak(flags[20:])==(4,4,0)
assert fill(0,0) is None and streak([True,fill(0,0),True])==(1,1,1)
assert fill(10,1)==90 and fill(1,1)==0 and fill(9,0)==100
rows=[[d,'X',0,4,d%4,0] for d in days]
a=grid(rows,days,['X'])
b=grid([[d,'X',0,4,(d+1)%4,0] for d in days],days,['X'])
close(compare(a,b,list(a))['unmet_gain'],0)
reject(grid,rows[:-1],days,['X'])
reject(grid,rows+[rows[0]],days,['X'])
reject(grid,[[120,'X',0,4,5,0]]+rows[1:],days,['X'])
actor=dict(enroute=True,arrival_day=181,carrier_job=dict(departure_day=179,eta=181,load_used=9))
assert motion(actor,{},'loaded',179)==('loaded',9)
actor['carrier_job'].update(departure_day=177,eta=179)
actor['arrival_day']=179
reject(motion,actor,{},'loaded',179)
assert opportunities([{'a':2},{'a':2},{},{'a':2}])==dict(positive=3,zero_days=1,longest=2,span_proxy=1)
moves=[dict(outcome=t,forecast={'z':'x'},src='x',first_same_ids=True) for t in (0,'moving','miss','censored')]
assert sales(moves)['hit_pct']==50 and sales(moves[1:2])['hit_pct'] is None
print('U1 fixtures PASS')
