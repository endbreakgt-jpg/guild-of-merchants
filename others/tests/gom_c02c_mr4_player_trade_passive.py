import pathlib,json,sys,hashlib
p=pathlib.Path(sys.argv[1])
for kind in ('full','off'):
 raw=(p/f'mr4-{kind}.log').read_bytes()
 lines=[x.split() for x in raw.decode().splitlines() if x.startswith(('opening ', 'state ', 'rng '))]
 h,*days,f=map(json.loads,(p/f'local-{kind}.jsonl').read_text().splitlines())
 assert len(lines)==10 and lines[0][1]==h['opening_digest']
 assert f['complete'] and int(lines[-1][1])==f['rng']
 for row,day in zip(lines[1:-1],days,strict=True):
  assert int(row[1])==day['day'] and row[2]==day['digest'] and int(row[4])==2160
 print(kind,hashlib.sha256(raw).hexdigest(),len(raw),sum(int(r[3]) for r in lines[1:-1])/8e6)
