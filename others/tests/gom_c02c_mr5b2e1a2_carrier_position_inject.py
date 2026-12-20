"""Only insert observer calls in a detached copy, reject source drift."""
from pathlib import Path
import hashlib,sys,shutil
root=Path.cwd()
dest=Path(sys.argv[1]).resolve()
assert dest!=root and not dest.is_relative_to(root)
prefix="gom_c02c_mr5b2e1a1_order_dispatch"
for suffix in ('probe','run'):
    rel=Path('others/tests')/(prefix+'_'+suffix+'.gd')
    shutil.copyfile(rel,dest/rel)
patches={
'mr4_sandbox': [],
'mr5b_position_start': [],
'mr5b_position': [],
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
hashes={'mr4_sandbox': '01c5a3eea52322f62e908f6478bcbad7e050aded5396e25bff03d9c60522e670','mr5b_position_start': '9bc9415b975754b00541a16c1256e9d75b290a0bab2beb14ccd0e3c006dd7f3c','mr5b_position': '332e99ed6f22f8bfe9f8a7ad0b3799cb5b376279026504e74f45326bd8e20d22','economy_market_trial': 'b085144c50e7222be919ac7d64252bf9b14e5fd33f3ce8920e20a625024dee99', 'purpose_orders': '06f640fa0cd52266deaff268de38580a62df0c44db766c0c401e7109eaee053e', 'mr4_trade': '4aa8e0e81daabe7fdaba822fda8b2480f346c4dfa0809601b7ce6c1e86d4fe4b', 'mr5b_dispatch': '567cbe094c89e3f56828fac793e4e242527fc438b575dca9bc07ea277f6e9022', 'mr5b_policy': '337c0027f9d813a894f0d3be9d3251af04c3ba4184d1272ee20812790fc834b3', 'mr5b_relay_policy': 'aa7dc097b4f7c101cd8425bda309cf865989ccdd832d02dc4e88be4fe23bbb52', 'mr5b_relay': 'ab893c56d3d4e81442fdd51743c31f5bd53abb3fb58c06f37873e57eae61b492'}
for name,changes in patches.items():
    rel=Path('scripts')/(name+'.gd')
    original=(root/rel).read_bytes()
    assert (dest/rel).read_bytes()==original and hashlib.sha256(original).hexdigest()==hashes[name]
    lines=original.decode().splitlines(True)
    for target,call in changes:
        indices=[i for i,line in enumerate(lines) if line.startswith(target)]
        assert len(indices)==1,(name,target,indices)
        lines.insert(indices[0],' '*(len(target)-len(target.lstrip()))+'preload("res://others/tests/'+prefix+'_probe.gd").'+call+'\n')
    # Virtual carts must never enter the actual #95 direct trace.
    if name == 'mr5b_policy':
        for i,line in enumerate(lines):
            if prefix+'_probe.gd' in line:
                indent=' '*(len(line)-len(line.lstrip()))
                lines[i]=indent+'if not data.has("virtual_position"):\n    '+line
    assert ''.join(l for l in lines if prefix+'_probe.gd' not in l).encode()==original
    (dest/rel).write_text(''.join(lines))
    print(name,len(changes),hashlib.sha256((dest/rel).read_bytes()).hexdigest())
path=dest/'scripts/mr5b_position.gd'
s=path.read_text()
assert s.count('"local": origin.rows')==1
path.write_text(s.replace('"local": origin.rows','"virtual_position": true, "local": origin.rows'))
print('marked virtual',hashlib.sha256(path.read_bytes()).hexdigest())
runner=dest/Path(__file__).with_name(Path(__file__).name.replace('_inject.py','_run.gd')).resolve().relative_to(root)
original=(root/runner.relative_to(dest)).read_text()
assert original.count('    return row')==1
runner.write_text(original.replace('    return row','    preload("res://others/tests/'+prefix+'_probe.gd").log95("end",[w.day])\n    return row'))
