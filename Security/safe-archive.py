#!/usr/bin/env python3
"""Extract only regular files/directories under one archive root (no links/devices)."""
import sys, tarfile, pathlib, os, shutil
archive, destination = sys.argv[1:]
dest = pathlib.Path(destination)
with tarfile.open(archive, 'r:gz') as t:
    members = t.getmembers()
    seen = set(); roots = set(); total = 0
    for m in members:
        p = pathlib.PurePosixPath(m.name)
        if p.is_absolute() or '..' in p.parts or not p.parts or not (m.isdir() or m.isfile()):
            raise SystemExit('Unsafe archive member')
        roots.add(p.parts[0]); parts = p.parts[1:]
        if not parts:
            if not m.isdir(): raise SystemExit('Invalid archive root')
            continue
        if parts in seen: raise SystemExit('Duplicate archive member')
        seen.add(parts); total += m.size
    if len(roots) != 1 or total > 1024**3: raise SystemExit('Invalid archive roots or size')
    for m in members:
        parts = pathlib.PurePosixPath(m.name).parts[1:]
        if not parts: continue
        p = dest.joinpath(*parts)
        if m.isdir(): p.mkdir(parents=True, exist_ok=True)
        else:
            p.parent.mkdir(parents=True, exist_ok=True)
            with t.extractfile(m) as src, p.open('xb') as out: shutil.copyfileobj(src,out)
            p.chmod(0o700 if m.mode & 0o111 else 0o600)
