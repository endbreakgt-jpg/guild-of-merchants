"""Inject in a fresh disposable worktree only. Run old as 'baseline', new as 'reference'."""
from pathlib import Path
import sys

assert sys.argv[1] in ("baseline", "reference")
p = Path("scripts/mr4_trade.gd")
s = p.read_text()
assert "func _observed_replan" not in s
s = s.replace("func _replan(", """func _replan(next: Dictionary, q: Dictionary, all_cities := false) -> bool:
    var ok := _observed_replan(next, q, all_cities)
    if not ok or all_cities:
        return ok
    var fields := ["stock", "price", "book", "offers", "external", "changes", "closed", "cargo", "lots", "consumed"]
    if CHECK_REFERENCE:
        var ref := _goods(q)
        assert(_observed_replan(ref, q, true))
        assert(ref.scans == 24 and next.scans == 1)
        for field in fields:
            assert(next[field] == ref[field], field)
        assert(next.purpose.rows == ref.purpose.rows)
        assert(next.deferred[q.city] == ref.deferred[q.city])
    var state := [w.day, q.actor, q.key, next.purpose.rows, next.deferred]
    for field in fields:
        state.append(next[field])
    print("candidate ", JSON.stringify(state, "", true, true).sha256_text())
    return true


func _observed_replan(""".replace("CHECK_REFERENCE", str(sys.argv[1] == "reference").lower()), 1)
s = s.replace("    var data := _payload(id)", '''    var data := _payload(id)
    print("payload ", JSON.stringify(data, "", true, true).sha256_text())''', 1)
assert "func _observed_replan" in s and 'print("payload "' in s
p.write_text(s)
