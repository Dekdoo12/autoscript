#!/usr/bin/env python3
"""Remove ONLY known stock V5 auto-menu line. Preserve custom root profiles."""
from pathlib import Path
import os
import stat
import tempfile
import sys

STOCK = '''if [ "$BASH" ]; then
if [ -f ~/.bashrc ]; then
. ~/.bashrc
fi
fi
mesg n || true
menu
'''
STOCKS = {STOCK.encode(), STOCK.replace('$BASH','/bin/bash').encode(), STOCK.replace('$BASH','/usr/bin/bash').encode()}
NEW = STOCK.removesuffix('menu\n') + '# KIZARU STORE VPN: ketik menu untuk membuka panel.\n'

def matches_stock(p):
    return not p.is_symlink() and p.is_file() and p.read_bytes() in STOCKS

def migrate(p):
    if not matches_stock(p):
        return False
    info=p.stat()
    original=p.read_bytes()
    if original not in STOCKS:
        return False
    fd,name=tempfile.mkstemp(prefix='.kizaru-profile.',dir=p.parent)
    try:
        with os.fdopen(fd,'wb') as out:
            os.fchown(out.fileno(),info.st_uid,info.st_gid)
            os.fchmod(out.fileno(),stat.S_IMODE(info.st_mode))
            out.write(NEW.encode())
        if p.is_symlink() or p.read_bytes() != original:
            raise RuntimeError('Profile berubah saat update')
        os.replace(name,p)
        return True
    finally:
        if os.path.exists(name): os.unlink(name)

if __name__=='__main__':
    if os.geteuid()!=0: sys.exit(1)
    if sys.argv[1:]==['--check']: sys.exit(0 if matches_stock(Path('/root/.profile')) else 1)
    print('Auto-menu login dinonaktifkan; ketik menu.' if migrate(Path('/root/.profile')) else 'Profile kustom/tidak ditemukan/sudah diperbarui; tidak diubah.')
