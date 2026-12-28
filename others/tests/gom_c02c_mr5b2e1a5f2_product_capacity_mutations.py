"""Fixture for two competing products with and without a held relay slot."""
from gom_c02c_mr5b2e1a5f2_product_capacity_audit import slot, run_two_pass_allocation
from gom_c02c_mr5b2e1a5d_infra_queue_dispatch import exclude


def exercise(fault=None):
    edge,src = "RT11","RE0010"
    a,b = "PR083","PR008"
    ka,kb = [slot(True,edge,src,p) for p in (a,b)]
    assert ka != kb and slot(False,edge,src,a) == slot(False,edge,src,b)
    cap = {ka:80,kb:80}
    held = {ka}
    if fault == "hold":
        held.add(kb)
    if fault == "debit":
        cap[kb] -= 64
    assert exclude(1,2,5,cap[ka],64,ka in held)==["hold"]
    assert not exclude(1,2,5,cap[kb],80,kb in held), "foreign hold/debit"
    options = []
    left = {}
    for rank,(pid,key,size) in enumerate(((a,ka,4),(b,kb,5))):
        buy,sell = "buy"+pid,"sell"+pid
        left[buy] = left[sell] = 1
        options.append((rank,buy,sell,"shared",ka if fault=="collision" else key,edge,src,size,1,pid))
    expected,_,rem,_ = run_two_pass_allocation(options,left,{"shared":5},cap,16)
    assert len(expected)==2 and rem=={ka:16,kb:0}, "cross competition"


if __name__=="__main__":
    if not __debug__:
        raise SystemExit("assertions required")
    exercise()
    for mutation in ("hold","debit","collision"):
        try:
            exercise(mutation)
        except AssertionError as exc:
            print("detected",mutation,str(exc))
        else:
            raise AssertionError(mutation)
