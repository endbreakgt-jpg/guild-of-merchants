from pathlib import Path
import sys,hashlib,shutil
root=Path.cwd()
dest=Path(sys.argv[1]).resolve()
assert not dest.is_relative_to(root)
probe=Path(__file__).resolve().relative_to(root).with_name(Path(__file__).stem[:-6]+'probe.gd')
shutil.copyfile(probe,dest/probe)
for name,digest,hooks in [
 ('production_system','0025455a8136f818ff87bf1c69e7901cec14da13c5240c6b7accc30e86a27ab7',
  [('    var ratios := _allocation_ratios(claims, ledger) if purpose == null else {}','allocated(day,purpose,claims)')]),
 ('purpose_orders','06f640fa0cd52266deaff268de38580a62df0c44db766c0c401e7109eaee053e',
  [('                intents[address] = intent','forecast(day,intent,row,market,receipts,previous.open.get(address,{}))'),
   ('        result["offers"] = offers','book(day,result)')])]:
    p=Path('scripts')/(name+'.gd')
    original=p.read_bytes()
    assert (dest/p).read_bytes()==original and hashlib.sha256(original).hexdigest()==digest
    lines=original.decode().splitlines(True)
    for anchor,call in hooks:
        matches=[i for i,line in enumerate(lines) if line.rstrip()==anchor]
        assert len(matches)==1,matches
        lines.insert(matches[0]+1,' '*(len(anchor)-len(anchor.lstrip()))+f'preload("res://{probe}").{call}\n')
    assert ''.join(l for l in lines if str(probe) not in l).encode()==original
    (dest/p).write_text(''.join(lines))
    print(name,hashlib.sha256((dest/p).read_bytes()).hexdigest())
