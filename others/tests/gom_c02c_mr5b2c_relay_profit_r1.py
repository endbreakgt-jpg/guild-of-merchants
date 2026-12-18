"""Reconcile reduced buy contracts, then challenge the observation checks."""
import json
import sys
from pathlib import Path
from gom_c02c_mr5b2c_relay_profit_check import terms

for mode,qty in [('floor_v1',1),('guard_v1',2)]:
    h,p=json.loads((Path(sys.argv[1])/('cap89'+mode+'.json')).read_text())
    obs=p['observation']
    assert h['profit']==mode and p['request']['origin']=='buy'
    assert p['quantity']==qty and obs['request']['quantity']==3
    terms(p,h)
    # Keep the current price high so the original current-only test passes.
    p['bid']=100
    terms(p,h)
    for obj,key,value in [(obs,'bid',p['ask']+1),(obs,'ask',p['ask']+1),
                          (obs['request'],'quantity',qty-1),(p['request'],'quantity',3)]:
        original=obj[key]
        obj[key]=value
        try:
            terms(p,h)
        except AssertionError:
            pass
        else:
            raise AssertionError(key)
        finally:
            obj[key]=original
    print(mode,'terms OK, tamper 4/4')
