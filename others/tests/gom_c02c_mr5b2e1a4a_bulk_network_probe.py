"""Instrument disposable copy only, after #98 inject."""
from pathlib import Path
import hashlib,sys
root=Path(sys.argv[1]).resolve()
assert not root.is_relative_to(Path.cwd())
p=Path("scripts/mr5bb_background.gd")
original=p.read_bytes()
assert (root/p).read_bytes()==original
assert hashlib.sha256(original).hexdigest()=="20e63a1fd6215f1831511d346022a83c6870c4e76d52151b7269bc3a213fea5c"
anchor=b'        var selected := select_jobs(m, quota.slots)\n'
hook=b'''        var board_path = OS.get_cmdline_user_args()[0]+".board"
        var access = FileAccess.WRITE
        if day > 119:
            access = FileAccess.READ_WRITE
        var board_file = FileAccess.open(board_path,access)
        board_file.seek_end()
        board_file.store_line(JSON.stringify([day,m.core._purpose_book.open,m.core._regional_offers,roads,closed_edges],"",true,true))
        board_file.close()
'''
assert original.count(anchor)==1
(root/p).write_bytes(original.replace(anchor,hook+anchor))
assert (root/p).read_bytes().replace(hook,b'')==original
