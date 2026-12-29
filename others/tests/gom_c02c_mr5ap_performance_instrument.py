"""Run once in a disposable benchmark worktree. Injection is never shipped in game scripts."""
from pathlib import Path
import re

targets = {
    "economy_market_trial": "prepare adopt _purpose_later_claims _validate_market",
    "purpose_orders": "prepare _local_plan",
    "purpose_order_forecast": "source_for sources",
    "purpose_order_demand": "snapshot",
    "purpose_stock": "fork allocate protect valid",
    "local_supply": "configure advance project protect",
    "regional_price": "reference_map market_references",
    "mr4_trade": "advance _trade_for _goods _freeze _replan _settle _publish _payload _morning",
    "mr4_intel": "_observe",
    "d3a_market_intel": "completed_day",
    "mr4_view": "_refresh",
    "household_demand_system": "prepare_market_day get_price_projection land_dated_repayment",
    "production_system": "prepare_market_day",
}
Path("scripts/mr5ap_timer.gd").write_text('''extends RefCounted
static var stack := []
static var sums := {}
static func enter(key: String):
    stack.append([key, Time.get_ticks_usec(), 0])

static func leave():
    var frame: Array = stack.pop_back()
    var duration: int = Time.get_ticks_usec() - frame[1]
    var bucket := "init"
    for call in stack:
        if call[0] == "mr4_trade._trade_for":
            bucket = "trade"
        elif call[0] == "economy_market_trial.prepare":
            bucket = "day"
        elif call[0] == "mr4_trade.advance" and bucket == "init":
            bucket = "other"
    if frame[0] == "economy_market_trial.prepare":
        bucket = "day"
    elif frame[0] == "mr4_trade._trade_for":
        bucket = "trade"
    elif frame[0] == "mr4_trade.advance":
        bucket = "other"
    var r: Array = sums.get_or_add(bucket + "/" + frame[0], [0,0,0])
    r[0] += 1
    r[1] += duration
    r[2] += duration - frame[2]
    if not stack.is_empty():
        stack.back()[2] += duration
''')
for stem, names in targets.items():
    p = Path('scripts') / (stem+'.gd')
    s = p.read_text()
    for name in names.split():
        m = re.search(r'^func '+name+r'\(([^)]*)\)(.*): *$',s,re.M)
        assert m, (stem,name)
        args = ', '.join(re.match(r'\w+',a.strip()).group() for a in m[1].split(',') if a.strip())
        void = 'void' in m[2]
        body = '    preload("res://scripts/mr5ap_timer.gd").enter("'+stem+'.'+name+'")\n'
        body += '    '+('' if void else 'var measured = ')+'timed_'+name+'('+args+')\n'
        body += '    preload("res://scripts/mr5ap_timer.gd").leave()\n'
        if not void:
            body += '    return measured\n'
        s = s[:m.end()]+'\n'+body+'\n'+s[m.start():].replace('func '+name+'(', 'func timed_'+name+'(',1)
    p.write_text(s)
p = next(Path('others/tests').glob('*mr5ap_performance_run.gd'))
s = p.read_text().replace('    var chain :=', '    preload("res://scripts/mr5ap_timer.gd").sums.clear()\n    var chain :=')
p.write_text(s.replace('    out.close()', '    print(JSON.stringify(preload("res://scripts/mr5ap_timer.gd").sums))\n    out.close()'))
