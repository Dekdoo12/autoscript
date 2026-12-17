"""Stage 2 health sampling tests with fake clocks, subprocess and temp state."""
import pathlib
import tempfile
import unittest
from unittest import mock
from test_stage1 import load
from test_stage9 import unit_info

h=load('health-monitor')

class LightMonitor(unittest.TestCase):
    def setUp(self):
        d=tempfile.TemporaryDirectory();self.addCleanup(d.cleanup)
        root=pathlib.Path(d.name)
        for k,v in dict(ROOT=root/'state',CONFIG=root/'config',LOCK_ROOT=root,XRAY_LOCK=root/'xray'/'lock',HISTORY=root/'state'/'history.jsonl',CERT=root/'cert').items():
            p=mock.patch.object(h,k,v);p.start();self.addCleanup(p.stop)
        self.c=dict(h.DEFAULT,monitor=True)
        h.private_dir(h.ROOT)

    def test_batch_one_command_and_unknown_invalid(self):
        u,v,w=h.UNITS[:3]
        def block(unit,state='active'):
            return 'Id='+unit+'\nLoadState=loaded\nActiveState='+state+'\nUnitFileState=enabled\nJob=\n'
        raw=block(u)+'\n'+block(v,'failed')+'\n'+block(v,'failed')+'\nId='+w+'\nActiveState=active\n'
        result=mock.Mock(returncode=1,stdout=raw)
        with mock.patch.object(h,'command',return_value=result) as cmd:
            self.assertEqual(set(h.show_units(h.UNITS)),{u})
            cmd.assert_called_once()
            self.assertEqual(cmd.call_args.args[0][-5:],list(h.UNITS))
        with mock.patch.object(h,'command',return_value=None):
            self.assertEqual(h.show_units(h.UNITS),{})

    def test_batch_observation_rechecks_only_failed(self):
        self.c['recovery']=True
        s=h.new_state()
        u=h.UNITS[0]
        infos={n:unit_info(n,'failed' if n==u else 'active') for n in h.UNITS}
        with mock.patch.object(h,'show_unit',side_effect=[unit_info(u),unit_info(u,'active')]) as one,mock.patch.object(h,'command',return_value=None) as cmd,mock.patch.object(h,'record'):
            h.update_units(self.c,s,100,infos);one.assert_not_called()
            h.update_units(self.c,s,200,infos)
            self.assertEqual(one.call_count,2)
            cmd.assert_called_once_with(['systemctl','start',u],20)
            self.assertEqual(s['units'][u]['attempts'],1)

    def test_steady_cpu_average_no_sleep_and_disk_cadence(self):
        cache=h.sample_cache(self.c,h.new_state(),'boot1',100)
        cache['cpu']=[100,50];cache['disk_at']=100
        with mock.patch.object(h,'cpu_ticks',return_value=(200,110)),mock.patch.object(h,'cpu_percent') as instant,mock.patch.object(h,'memory_percent',return_value=26),mock.patch.object(h,'disk_percent',return_value=5) as disk:
            self.assertEqual(h.scheduled_resources(self.c,cache,280),{'cpu':40,'ram':26})
            instant.assert_not_called();disk.assert_not_called()
            self.assertEqual(cache['cpu'],[200,110])
            self.assertEqual(h.scheduled_resources(self.c,cache,460)['disk'],5)
            disk.assert_called_once()

    def test_first_or_reset_cpu_has_no_stale_average(self):
        cache=h.sample_cache(self.c,h.new_state(),'boot1',100)
        with mock.patch.object(h,'cpu_ticks',side_effect=[(100,50),(105,52)]),mock.patch.object(h,'cpu_percent',return_value=37) as instant,mock.patch.object(h,'memory_percent',return_value=26),mock.patch.object(h,'disk_percent',return_value=5):
            self.assertEqual(h.scheduled_resources(self.c,cache,100)['cpu'],37)
            instant.assert_called_once()
            self.assertEqual(cache['cpu'],[105,52])

    def test_ssl_cadence_and_file_change(self):
        cache=h.sample_cache(self.c,h.new_state(),'boot1',100)
        h.CERT.write_text('old')
        due,sig=h.ssl_due(cache,100);self.assertTrue(due)
        cache.update(ssl_at=100,ssl_sig=sig,ssl_ok=True)
        self.assertFalse(h.ssl_due(cache,280)[0])
        self.assertTrue(h.ssl_due(cache,3700)[0])
        h.CERT.write_text('replacement')
        self.assertTrue(h.ssl_due(cache,280)[0])
        cache.update(ssl_sig=h.certificate_signature(),ssl_ok=False)
        self.assertFalse(h.ssl_due(cache,280)[0])
        self.assertTrue(h.ssl_due(cache,400)[0])

    def test_stale_sample_discarded_not_incident_budget(self):
        s=h.new_state();s.update(boot='boot1',last=100)
        s['units'][h.UNITS[0]]=dict(h.incident(),attempts=2)
        cache=h.sample_cache(self.c,s,'boot1',100);cache['cpu']=[100,50]
        h.atomic(h.ROOT/'sample.json',cache,durable=False)
        self.assertEqual(h.sample_cache(self.c,s,'boot1',280)['cpu'],[100,50])
        self.assertIsNone(h.sample_cache(self.c,s,'boot2',280)['cpu'])
        self.assertIsNone(h.sample_cache(self.c,s,'boot1',1000)['cpu'])
        self.assertIsNone(h.sample_cache(dict(self.c,ssl=7),s,'boot1',280)['cpu'])
        self.assertEqual(s['units'][h.UNITS[0]]['attempts'],2)
        (h.ROOT/'sample.json').write_text('invalid')
        self.assertIsNone(h.sample_cache(self.c,s,'boot1',280)['cpu'])

    def test_healthy_tick_one_durable_write_and_batch(self):
        h.configure(monitor=True)
        with mock.patch.object(h,'boot_id',return_value='boot1'),mock.patch.object(h.time,'monotonic',side_effect=[100,280]),mock.patch.object(h,'scheduled_resources',return_value={}),mock.patch.object(h,'show_units',return_value={n:unit_info(n,'active') for n in h.UNITS}) as batch,mock.patch.object(h,'certificate_signature',return_value=[1,2,3,4,5]),mock.patch.object(h,'certificate_days',return_value=57) as ssl,mock.patch.object(h,'save_state',wraps=h.save_state) as save:
            h.tick();h.tick()
            # First SSL initialization needs a durable transition; steady tick exactly one.
            self.assertEqual(batch.call_count,2);ssl.assert_called_once()
            self.assertEqual(save.call_count,3)

    def test_off_preserved_no_collectors(self):
        h.configure(monitor=False,recovery=False,notify=True,interval=5)
        with mock.patch.object(h,'scheduled_resources') as r,mock.patch.object(h,'show_units') as u,mock.patch.object(h,'certificate_days') as ssl:
            self.assertEqual(h.tick(),0);r.assert_not_called();u.assert_not_called();ssl.assert_not_called()
        self.assertFalse(h.settings()['monitor']);self.assertTrue(h.settings()['notify'])
        self.assertEqual(h.settings()['interval'],5)

if __name__=='__main__':unittest.main()
