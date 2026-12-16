"""Stage 5 regression fixtures: no live proxy reload, accounts, or signals."""
import datetime as dt, importlib.machinery, importlib.util, json, os, pathlib, tempfile, time, unittest, zipfile
from unittest import mock
import test_stage3
from test_stage3 import x,sessions
from test_stage1 import BASE
ROOT=pathlib.Path(__file__).resolve().parents[1]
class Stage5Tests(unittest.TestCase):
    def setUp(self):
        self.case=test_stage3.Stage3();self.case.setUp();self.addCleanup(self.case.doCleanups)
        self.root=self.case.root
        self.case.patch(x,'checkpoint_before_restart',mock.Mock())
        self.case.patch(x,'ACCESS',self.root/'access.log')
        self.case.patch(sessions,'CACHE',self.root/'cache'/'session-cache.json')
        self.now=time.time()
    def line(self,seconds,ip,user='alice'):
        stamp=dt.datetime.fromtimestamp(self.now+seconds).strftime('%Y/%m/%d %H:%M:%S')
        return f'{stamp} from tcp:{ip}:1234 accepted tcp:example.com:443 email: {user}\n'
    def test_large_log_reads_only_recent_tail(self):
        # 64 MiB sparse historical prefix; timestamped older boundary lets tail reader stop safely.
        with x.ACCESS.open('wb') as f:
            f.seek(64*1024*1024)
            f.write(('\n'+self.line(-90,'1.2.3.4')+self.line(-5,'8.8.8.8')).encode())
        start=time.monotonic()
        data=x.log_data(self.now)
        self.assertIsNotNone(data)
        self.assertLess(len(data),x.LOG_BLOCK*2)
        self.assertEqual(x.observed(data,self.now,{'alice'}),{'alice':1})
        print('Large Xray log tail fixture:',x.ACCESS.stat().st_size,'bytes; read',len(data),'bytes in',round(time.monotonic()-start,4),'s')
    def test_rotation_combines_current_and_previous(self):
        # Old rotation supplies first half of both overlapping intervals.
        pathlib.Path(str(x.ACCESS)+'.1').write_text(self.line(-90,'1.1.1.1')+self.line(-45,'1.1.1.1')+self.line(-43,'8.8.8.8')+self.line(-30,'1.1.1.1')+self.line(-28,'8.8.8.8'))
        x.ACCESS.write_text(self.line(-15,'1.1.1.1')+self.line(-13,'8.8.8.8'))
        self.assertEqual(x.observed(x.log_data(self.now),self.now,{'alice'}),{'alice':2})
    def test_incomplete_window_fails_closed(self):
        with x.ACCESS.open('wb') as f:f.write((self.line(-1,'1.1.1.1')*100).encode())
        with mock.patch.object(x,'LOG_MAX',1024),mock.patch.object(x,'LOG_BLOCK',256):
            self.assertIsNone(x.log_data(self.now))
    def test_partial_final_line_not_counted(self):
        x.ACCESS.write_text(self.line(-40,'1.1.1.1')+self.line(-1,'8.8.8.8','bob').rstrip('\n'))
        self.assertEqual(x.observed(x.log_data(self.now),self.now,{'alice','bob'}),{'alice':1})
    def test_mapped_ipv6_does_not_duplicate_ipv4(self):
        log=''.join(self.line(t,ip) for t,ip in [(-50,'1.1.1.1'),(-45,'[::ffff:1.1.1.1]'),(-30,'1.1.1.1'),(-25,'[::ffff:1.1.1.1]'),(-10,'1.1.1.1'),(-5,'[::ffff:1.1.1.1]')])
        self.assertEqual(x.observed(log,self.now,{'alice'}),{'alice':1})
    def test_confirmation_independent_and_batched(self):
        for i,proto in enumerate(x.PROTOS):self.case.create(proto,'u'+str(i))
        counts={'u0':4,'u1':5,'u2':6}
        x.restart.reset_mock()
        with mock.patch.object(x,'log_data',return_value='fixture') as read_log,mock.patch.object(x,'observed',return_value=counts),mock.patch.object(x,'proxy_ready',return_value=True):
            with mock.patch.object(x.time,'time',return_value=1000):
                self.assertEqual(x.ip_check_many(tuple(x.PROTOS)),0)
                x.restart.assert_not_called()
            with mock.patch.object(x.time,'time',return_value=1005):
                self.assertEqual(x.ip_check_many(tuple(x.PROTOS)),0)
                x.restart.assert_not_called()
            with mock.patch.object(x.time,'time',return_value=1015):
                self.assertEqual(x.ip_check_many(tuple(x.PROTOS)),0)
                self.assertEqual(x.restart.call_count,1)
            self.assertEqual(read_log.call_count,3) # one read per cycle, not three
        self.assertEqual(len(json.loads(x.STATE.read_text())),3)
    def test_unknown_proxy_never_enforces(self):
        with mock.patch.object(x,'proxy_ready',return_value=False),mock.patch.object(x,'activity_rows_many',side_effect=AssertionError('must not enforce')):
            self.assertEqual(x.ip_check('vmess'),1)
    def test_incomplete_read_resets_confirmation(self):
        self.case.create('vmess','alice')
        with mock.patch.object(x,'proxy_ready',return_value=True),mock.patch.object(x,'observed',return_value={'alice':4}):
            with mock.patch.object(x.time,'time',return_value=1000),mock.patch.object(x,'log_data',return_value='fixture'):
                self.assertEqual(x.ip_check('vmess'),0)
            with mock.patch.object(x.time,'time',return_value=1015),mock.patch.object(x,'log_data',return_value=None):
                with self.assertRaises(x.Failure):x.ip_check('vmess')
            with mock.patch.object(x.time,'time',return_value=1030),mock.patch.object(x,'log_data',return_value='fixture'):
                self.assertEqual(x.ip_check('vmess'),0)
                self.assertEqual(len(x.parse_config(x.CONF.read_text())[2]),2)
    def test_worker_deduplication_preserves_active_protocols(self):
        with mock.patch.object(x,'enabled_ip_protocols',return_value=('vmess','trojan')),mock.patch.object(x,'ip_check_many',return_value=0) as run:
            with mock.patch.object(x.time,'monotonic',return_value=100):
                self.assertEqual(x.ip_check_enabled(),0)
                self.assertEqual(x.ip_check_enabled(),0)
            run.assert_called_once_with(('vmess','trojan'),recheck=True)
    def test_cache_only_accepts_same_boot_and_process(self):
        row=('openssh',500,'bob','192.0.2.3',self.now-5)
        live={500:('openssh',self.now-10,'sshd: bob [priv]')}
        sessions.cache_rows(10,live,[row])
        self.assertEqual(sessions.cached_rows(10,live),{500:row})
        self.assertEqual(sessions.cached_rows(11,live),{})
        self.assertEqual(sessions.cached_rows(10,{500:('openssh',self.now-1,'sshd: bob [priv]')}),{})
        self.assertEqual(sessions.cached_rows(10,{500:('openssh',self.now-10,'sshd: other [priv]')}),{})
    def test_ssh_cache_rejects_unsafe_permissions(self):
        row=('dropbear',123,'alice','192.0.2.4',self.now-1); live={123:('dropbear',self.now-5,'dropbear')}
        sessions.cache_rows(10,live,[row])
        sessions.CACHE.chmod(0o644)
        self.assertEqual(sessions.cached_rows(10,live),{})
    def proxy_module(self):
        with zipfile.ZipFile(ROOT/'Cdy/menu.zip') as z:
            file=self.root/'proxy.py';file.write_bytes(z.read('menu/xray-proxy-ip',pwd=b'HeyHeyMauDecryptYaAwokawok'))
        spec=importlib.util.spec_from_loader('proxy',importlib.machinery.SourceFileLoader('proxy',str(file)))
        proxy=importlib.util.module_from_spec(spec);spec.loader.exec_module(proxy)
        return proxy
    def test_proxy_template_idempotent_and_preserves_custom_locations(self):
        proxy=self.proxy_module()
        n=(ROOT/'Cfg/xray.conf').read_text();h=(ROOT/'Cfg/haproxy.cfg').read_text()
        self.assertTrue(proxy.ready(n,h))
        self.assertEqual(proxy.transform(n,h),(n,h))
        self.assertIn('default $proxy_protocol_addr',n)
        self.assertIn('1 $autoscript_cf_client',n)
        self.assertNotIn('$http_x_forwarded_for',n)
        self.assertIn('server dropbear_server 127.0.0.1:2223 check',h)
        with self.assertRaises(ValueError):proxy.transform('custom nginx','custom HAProxy')
    def test_proxy_failed_reload_preserves_original_files(self):
        proxy=self.proxy_module()
        ng=self.root/'nginx'/'conf.d'/'xray.conf';ng.parent.mkdir(parents=True)
        hap=self.root/'haproxy.cfg'
        n=(ROOT/'Cfg/xray.conf').read_text()[len(proxy.PREFIX):]
        n=n.replace('listen 127.0.0.1:1010 proxy_protocol','listen 1010').replace('listen 127.0.0.1:1013 proxy_protocol http2 so_keepalive=on reuseport;\n    set_real_ip_from 127.0.0.1;\n    real_ip_header proxy_protocol;','listen 1013 http2 so_keepalive=on reuseport;').replace('$autoscript_source_ip','$http_x_forwarded_for')
        h=(ROOT/'Cfg/haproxy.cfg').read_text().replace(' check send-proxy',' check')
        ng.write_text(n);hap.write_text(h)
        with mock.patch.object(proxy,'NGINX',ng),mock.patch.object(proxy,'HAP',hap),mock.patch.object(proxy,'run',return_value=True),mock.patch.object(proxy,'validate',return_value=True),mock.patch.object(proxy,'reload_services',side_effect=[False,True]):
            self.assertEqual(proxy.migrate(),1)
        self.assertEqual(ng.read_text(),n);self.assertEqual(hap.read_text(),h)
    def test_service_generation_cache_avoids_repeated_systemctl(self):
        with mock.patch.object(x,'_SERVICE_CACHE',None),mock.patch.object(x,'pid_start',return_value=100),mock.patch.object(x.subprocess,'run',return_value=mock.Mock(returncode=0,stdout='InvocationID='+'a'*32+'\nMainPID=123\n')) as cmd:
            self.assertEqual(x.service_epoch(),'a'*32)
            self.assertEqual(x.service_epoch(),'a'*32)
            self.assertEqual(cmd.call_count,1)
    def test_unchanged_quota_counter_does_not_write_again(self):
        self.case.create('vmess','alice')
        x.account_sample('vmess','alice','a',10)
        with mock.patch.object(x,'write_atomic',side_effect=AssertionError('no repeated write')):
            x.account_sample('vmess','alice','a',10)
    def test_ssh_grace_cooldown(self):
        policy=x.timers
        self.assertFalse(policy.cooldown('ssh','alice'))
        policy.cooldown('ssh','alice',time.time())
        self.assertTrue(policy.cooldown('ssh','alice',readonly=True))
if __name__=='__main__':unittest.main()
