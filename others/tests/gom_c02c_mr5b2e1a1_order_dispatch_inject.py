"""Only insert observer calls in a detached copy, reject source drift."""
from pathlib import Path
import hashlib,sys,shutil
root=Path.cwd()
dest=Path(sys.argv[1]).resolve()
assert dest!=root and not dest.is_relative_to(root)
prefix=Path(__file__).stem.removesuffix('_inject')
for suffix in ('probe','run'):
    rel=Path('others/tests')/(prefix+'_'+suffix+'.gd')
    shutil.copyfile(rel,dest/rel)
patches={
'economy_market_trial':[
('    var c: Dictionary','intake(day,household_stock,later)'),
('    if fail_at == "household":','substitute95(day,c.report.substitutions)')],
'purpose_orders':[
('        days[city] = sim.elapsed','plans95(day,city,sim)'),
('                intents[address] = intent','forecast95(day,city,pid,purpose,row,market,receipts,previous.open.get(address,{}))'),
('    var result := {"ok": true, "book": next.book}','issued95(day,next.book)')],
'mr4_trade':[
('        var entry := {"actor": active_id','before95(w.day,i,active_id,w.traders,core._purpose_book,w.city_private,w.cities)'),
('    var detail := {"counts":selection.counts','reports95(data,selection)'),
('        detail.attempts += 1','log95("formal_relay",[candidate,result])')],
'mr5b_dispatch':[
('    entry.plan = plan','log95("direct",[data,plan])'),
('        if j.has("error"):','log95("formal",[line,j,str(budget)])'),
('    if m.profit_mode!="off" and not jobs.is_empty()','log95("fare",[jobs,fare])')],
'mr5b_policy':[
('                rejected[reason] =','log95("excluded",[key,reason])'),
('        lines.sort_custom(higher)','log95("lines",[dst,lines])'),
('                rejected["capacity"] =','log95("capacity",[line,limit])'),
('            if data.get("guard",false) and reward < cost:','log95("cart",[dst,cart,reward,cost,data.cash])')],
'mr5b_relay_policy':[
('                        if chosen == 0:','try95(key,other,origin,chosen,reason,ceiling)')],
'mr5b_relay':[
('        if not p.ok:', 'log95("attempt",[request,candidate.bid,p])')],
}
hashes={'economy_market_trial': 'b085144c50e7222be919ac7d64252bf9b14e5fd33f3ce8920e20a625024dee99', 'purpose_orders': '06f640fa0cd52266deaff268de38580a62df0c44db766c0c401e7109eaee053e', 'mr4_trade': 'b87d9ebdf680babaa273b2ecd2cae76c4723c81ff35cb6c17f5b598e2d09b0d6', 'mr5b_dispatch': '1263fcd6d0044172a22519f0af83a4d98bd6046bcdd9bc825f2cbcb26b639e24', 'mr5b_policy': '337c0027f9d813a894f0d3be9d3251af04c3ba4184d1272ee20812790fc834b3', 'mr5b_relay_policy': 'aa7dc097b4f7c101cd8425bda309cf865989ccdd832d02dc4e88be4fe23bbb52', 'mr5b_relay': 'ab893c56d3d4e81442fdd51743c31f5bd53abb3fb58c06f37873e57eae61b492'}
for name,changes in patches.items():
    rel=Path('scripts')/(name+'.gd')
    original=(root/rel).read_bytes()
    assert (dest/rel).read_bytes()==original and hashlib.sha256(original).hexdigest()==hashes[name]
    lines=original.decode().splitlines(True)
    for target,call in changes:
        indices=[i for i,line in enumerate(lines) if line.startswith(target)]
        assert len(indices)==1,(name,target,indices)
        lines.insert(indices[0],' '*(len(target)-len(target.lstrip()))+'preload("res://others/tests/'+prefix+'_probe.gd").'+call+'\n')
    assert ''.join(l for l in lines if prefix+'_probe.gd' not in l).encode()==original
    (dest/rel).write_text(''.join(lines))
    print(name,len(changes),hashlib.sha256((dest/rel).read_bytes()).hexdigest())
