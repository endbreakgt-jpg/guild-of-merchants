from pathlib import Path
import shutil,sys
root=Path(sys.argv[1]).resolve()
assert not root.is_relative_to(Path.cwd())
probe=Path(__file__).resolve().relative_to(Path.cwd()).with_name(Path(__file__).stem[:-6]+'capture.gd')
shutil.copyfile(probe,root/probe)
for name,anchor,call in [('mr4_trade','        if relay != null and not relay.assignment(active_id).is_empty():','self,active_id,[]'),
                         ('mr5bb_background','        event.merge(quota)','m,"",selected.jobs')]:
    p=Path('scripts')/(name+'.gd')
    raw=p.read_bytes()
    assert raw==(root/p).read_bytes() and raw.count(anchor.encode())==1
    hook=f'        preload("res://{probe}").take({call})\n'.encode()
    (root/p).write_bytes(raw.replace(anchor.encode(),hook+anchor.encode()))
    assert (root/p).read_bytes().replace(hook,b'')==raw
