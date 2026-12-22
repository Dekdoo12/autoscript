"""Offline tests: no system users, services, helper execution or production journal."""
import importlib.util
from pathlib import Path
from types import SimpleNamespace
from unittest import TestCase, main, mock
import contextlib
import datetime
import tempfile
import sys
import zipfile
import uuid
import os

ROOT=Path(__file__).resolve().parents[1]
source_dir=tempfile.TemporaryDirectory()
with zipfile.ZipFile(ROOT/'Optional/api-source.zip') as z:
    for member in ('account_bridge.py','transaction_bridge.py'):
        (Path(source_dir.name)/member).write_bytes(z.read(member))
# Test the EXACT deployed bundle rather than separate copies.
spec=importlib.util.spec_from_file_location('account_bridge',Path(source_dir.name)/'account_bridge.py')
bridge=importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)
old_module=sys.modules.get('account_bridge')
sys.modules['account_bridge']=bridge
try:
    tspec=importlib.util.spec_from_file_location('tahap11_tx',Path(source_dir.name)/'transaction_bridge.py')
    tx=importlib.util.module_from_spec(tspec)
    tspec.loader.exec_module(tx)
finally:
    if old_module is None: sys.modules.pop('account_bridge',None)
    else: sys.modules['account_bridge']=old_module

class RejectionTests(TestCase):
    def test_exact_pre_mutation(self):
        tmp=tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        path=Path(tmp.name)/'helper'
        path.write_bytes(b'audited helper')
        with mock.patch.dict(bridge.AUDITED_HELPERS,{'xray':bridge.hashlib.sha256(b'audited helper').hexdigest()}):
            for action,reason in [
                ('create','Username sudah digunakan (aktif atau locked).'),
                ('renew','Akun tidak ditemukan atau status ganda.'),
                ('delete','Akun tidak ditemukan atau jadwal trial sudah berubah.'),
                ('create','Service Xray tidak aktif; akun tidak diubah.')]:
                p=SimpleNamespace(returncode=1,stderr='Xray: '+reason+'\n')
                self.assertEqual(bridge.audited_rejection('vmess',[action],path,p),reason)
                p.stderr+='unrelated output'
                self.assertIsNone(bridge.audited_rejection('vmess',[action],path,p))
            for reason in ['Perubahan gagal; konfigurasi lama dikembalikan.','Gagal menyimpan perubahan Xray; periksa cadangan dan service.','Sebagian data per-akun gagal dibersihkan: /secret']:
                self.assertIsNone(bridge.audited_rejection('vmess',['delete'],path,SimpleNamespace(returncode=1,stderr='Xray: '+reason)))
        self.assertIsNone(bridge.audited_rejection('vmess',['create'],path,SimpleNamespace(returncode=1,stderr='Xray: Service Xray tidak aktif; akun tidak diubah.')))

    def test_subprocess_nonzero_uncertain_or_rejected(self):
        with mock.patch.object(bridge,'helper_matches',return_value=True),mock.patch.object(bridge,'audited_rejection',return_value='Akun tidak ditemukan.'),mock.patch.object(bridge.subprocess,'run',return_value=SimpleNamespace(returncode=1)):
            with self.assertRaises(bridge.Rejected):bridge.call('ssh',['delete','user'])
        with mock.patch.object(bridge,'helper_matches',return_value=True),mock.patch.object(bridge,'audited_rejection',return_value=None),mock.patch.object(bridge.subprocess,'run',return_value=SimpleNamespace(returncode=1)):
            with self.assertRaises(bridge.Uncertain):bridge.call('ssh',['delete','user'])

    def test_ssh_renew_verified_rollback_and_failed_rollback(self):
        for rollback_works in (True,False):
            with tempfile.TemporaryDirectory() as tmp:
                root=Path(tmp); db=root/'db'; db.write_text('#ssh# user pass 0 3 01 Jan, 2099\n')
                limit=root/'limit'; limit.mkdir(); (limit/'user').write_text('3\n')
                job=root/'job'; job.write_text('old')
                before=[p.read_text() for p in (db,limit/'user',job)]
                current=[25000]; attempt=[0]
                def run(args):
                    attempt[0]+=1
                    if attempt[0]==1:
                        current[0]=(datetime.date.fromisoformat(args[2])-datetime.date(1970,1,1)).days
                        return 0
                    if not rollback_works:return 1
                    current[0]=25000
                    return 0
                def atomic(p,v):
                    if p==db and attempt[0]==1:raise OSError('mock write fail')
                    p.write_text(v)
                mod=SimpleNamespace(DB=db,LIMIT=limit,guard=contextlib.nullcontext,read=lambda p:p.read_text() if p.exists() else '',
                    records=lambda _: {'user':['#ssh# user pass 0 3 01 Jan, 2099']},identity=lambda *args:None,
                    expiry=lambda _:current[0],trial_path=lambda _:job,run=run,atomic=atomic,Failure=RuntimeError)
                with mock.patch.object(bridge,'helper_matches',return_value=True),self.assertRaises(bridge.Rejected if rollback_works else bridge.Uncertain):
                    bridge.ssh_renew(mod,'user','5','2')
                if rollback_works:
                    self.assertEqual(current[0],25000)
                    self.assertEqual([p.read_text() for p in (db,limit/'user',job)],before)

    def test_unreviewed_helper_never_reclassified(self):
        with mock.patch.object(bridge,'helper_matches',return_value=False),mock.patch.object(bridge,'audited_rejection',return_value='Akun tidak ditemukan.') as classify,mock.patch.object(bridge.subprocess,'run',return_value=SimpleNamespace(returncode=1)):
            with self.assertRaises(bridge.Uncertain):bridge.call('ssh',['delete','user'])
            classify.assert_not_called()

    def test_real_bundled_helper_hashes(self):
        # The signed-by-hash compatibility list matches exact helper bytes shipped.
        from test_stage7 import inner
        with tempfile.TemporaryDirectory() as tmp:
            for name,member in [('ssh','ssh-account-safe'),('xray','xray-account')]:
                p=Path(tmp)/member
                p.write_bytes(inner(member))
                self.assertTrue(bridge.helper_matches(name,p))
                p.write_bytes(p.read_bytes()+b'\n')
                self.assertFalse(bridge.helper_matches(name,p))

    def test_journal_rejection_and_unknown_no_replay(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)/'journal'
            old_umask=os.umask(0o077)
            try:
                for exc,expected in [(bridge.Rejected('Akun tidak ditemukan.'),'REJECTED'),(bridge.Uncertain('timeout'),'UNKNOWN')]:
                    tid=str(uuid.uuid4())
                    executor=mock.Mock(side_effect=exc)
                    r=tx.transact(tid,'delete','ssh',['alice'],root,executor)
                    self.assertEqual(r['transaction_state'],expected)
                    self.assertEqual(tx.transact(tid,root=root),r)
                    self.assertEqual(tx.transact(tid,'delete','ssh',['alice'],root,executor),r)
                    executor.assert_called_once()
            finally: os.umask(old_umask)

if __name__=='__main__':main()
