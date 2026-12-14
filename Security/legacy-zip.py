#!/usr/bin/python3
"""Extract legacy backup into an empty private review directory. No system writes."""
import argparse, pathlib, shutil, stat, zipfile

def extract(archive, dest):
    dest=pathlib.Path(dest)
    if dest.is_symlink() or not dest.is_dir() or any(dest.iterdir()): raise ValueError('Direktori review harus kosong')
    with zipfile.ZipFile(archive) as z:
        infos=z.infolist(); seen=set(); total=0
        if len(infos)>50000: raise ValueError('Terlalu banyak anggota ZIP')
        for i in infos:
            name=i.filename; p=pathlib.PurePosixPath(name); mode=i.external_attr>>16
            if not p.parts or p.parts[0]!='backup' or p.is_absolute() or '..' in p.parts or '\\' in name or p in seen or stat.S_IFMT(mode) not in (0,stat.S_IFREG,stat.S_IFDIR) or i.flag_bits&1:
                raise ValueError('Anggota backup ZIP tidak aman')
            if len(p.parts)==1 and not i.is_dir(): raise ValueError('Root backup tidak valid')
            total+=i.file_size;seen.add(p)
            if total>2*1024**3: raise ValueError('Backup terlalu besar untuk restore legacy')
        if not any(len(p.parts)>1 for p in seen): raise ValueError('Backup kosong')
        for i in infos:
            p=dest.joinpath(*pathlib.PurePosixPath(i.filename).parts)
            if i.is_dir(): p.mkdir(parents=True,exist_ok=True,mode=0o700);continue
            p.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
            with z.open(i) as src,p.open('xb') as out: shutil.copyfileobj(src,out)
            p.chmod(0o600)
if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('archive');p.add_argument('dest');a=p.parse_args()
    try: extract(a.archive,a.dest)
    except (ValueError,OSError,zipfile.BadZipFile) as e: p.exit(1,'Backup ditolak: '+str(e)+'\n')
