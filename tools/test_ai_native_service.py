"""Host contract regression; real native process checks are in the independent gate."""
import copy
import unittest
from ai_native_service import ServiceError, decode, encode, validate_plan, validate_row, validate_query

class NativeContractTests(unittest.TestCase):
    def rejected(self,op,plan):
        with self.assertRaises(ServiceError): validate_plan(op,plan)
    def test_six_interfaces(self):
        self.assertEqual(validate_plan('calcs',{}),{})
        self.assertEqual(validate_plan('trade',{}),{})
        self.assertEqual(validate_plan('itemisation',{'item':{'kind':'life','value':100}})['item']['value'],100)
        self.assertEqual(validate_plan('passive_tree',{'tree':{'adds':[],'removes':[6289]}})['tree']['adds'],[])
        self.assertEqual(validate_plan('skill_gems',{'gem':{'groupIndex':5,'gemIndex':2,'oldSkillId':'SupportIncreasedCriticalDamage','oldLevel':21,'oldQuality':20,'level':20,'quality':20,'gemId':'same'}})['gem']['level'],20)
        self.assertEqual(validate_plan('configuration',{'edits':[{'key':'multiplierRage','old':111,'new':20}]})['edits'][0]['new'],20)
    def test_unknown_operation(self): self.rejected('market',{})
    def test_unknown_field(self): self.rejected('calcs',{'file':'../secret'})
    def test_no_raw_modifiers(self): self.rejected('itemisation',{'item':{'kind':'life','value':100,'raw':'arbitrary'}})
    def test_no_roll_increase(self): self.rejected('itemisation',{'item':{'kind':'life','value':130}})
    def test_bool_not_number(self): self.rejected('itemisation',{'item':{'kind':'life','value':True}})
    def test_no_unfunded(self): self.rejected('passive_tree',{'tree':{'adds':[1,2],'removes':[3]}})
    def test_no_duplicate_node(self): self.rejected('passive_tree',{'tree':{'adds':[1],'removes':[1]}})
    def test_config_no_inflation(self): self.rejected('configuration',{'edits':[{'key':'multiplierRage','old':111,'new':112}]})
    def test_duplicate_config(self): self.rejected('configuration',{'edits':[{'key':'usePowerCharges','old':True,'new':False}]*2})
    def test_duplicate_json(self):
        with self.assertRaises(ServiceError): decode(b'{"a":1,"a":2}')
    def test_nonfinite(self):
        with self.assertRaises(ServiceError): decode(b'{"v":NaN}')
    def test_oversize(self):
        with self.assertRaises(ServiceError): decode(b' '*65537,65536)
    def test_deep_json(self):
        with self.assertRaises(ServiceError): decode(b'['*40+b'0'+b']'*40)
    def test_empty_combined(self): self.rejected('combined',{})
    def test_guard_rejection(self):
        good=dict(status='rejected',cpuMs=1,preservation=7,unchanged=True,reason=12)
        self.assertEqual(validate_row(good,'skill_gems'),good)
        with self.assertRaises(ServiceError): validate_row(dict(good,preservation=6),'skill_gems')
    def test_blocked_not_measured(self):
        r=dict(status='blocked',cpuMs=0,preservation=6,unchanged=False,reason=20,category=1,errorLine=0)
        self.assertEqual(validate_row(r,'calcs')['status'],'blocked')
        with self.assertRaises(ServiceError): validate_row(dict(r,status='measured'),'calcs')
    def test_no_incomplete_query(self):
        with self.assertRaises(ServiceError): validate_query({})
    def test_stable_serialisation(self): self.assertEqual(encode({'z':2,'a':1}),b'{"a":1,"z":2}')


class NativeIntegrationCorrectionTests(unittest.TestCase):
    def query(self):
        return {'callbacks': 1, 'locks': [{'classification': 'conservative_preserve_not_proven_essential', 'kind': 'strike_coverage', 'method': 'native_hash', 'min': 2, 'tradeId': 'implicit.stat_1661253443'}, {'classification': 'conservative_preserve_not_proven_essential', 'kind': 'strength_scaling', 'method': 'exact_catalog', 'min': 3, 'tradeId': 'implicit.stat_4274080377'}], 'missingFlexible': ['armour'], 'modWeights': [{'invert': False, 'label': 'chaos_resistance', 'meanStatDiff': 63.276332910978, 'tradeId': 'explicit.stat_2923486259', 'weight': 3.1638166455489}, {'invert': False, 'label': 'strength', 'meanStatDiff': 23.218044964685, 'tradeId': 'explicit.stat_4080418644', 'weight': 0.70357712014198}, {'invert': False, 'label': 'attack_speed', 'meanStatDiff': 10.033851796339, 'tradeId': 'explicit.stat_681332047', 'weight': 0.83615431636161}, {'invert': False, 'label': 'life', 'meanStatDiff': 6.7549730116674, 'tradeId': 'explicit.stat_3299347043', 'weight': 0.1164650519253}, {'invert': False, 'label': 'melee_damage', 'meanStatDiff': 4.7367001186873, 'tradeId': 'explicit.stat_1002362373', 'weight': 0.16916786138169}], 'nativeCalls': 7, 'nativeThreshold': 82.131597349115, 'popupUnchanged': True, 'query': {'filters': {'misc_filters': {'disabled': False, 'filters': {'mirrored': False}}, 'req_filters': {'disabled': False, 'filters': {'lvl': {'max': 100}}}, 'socket_filters': {'disabled': False, 'filters': {'links': {'max': 4, 'min': 4}, 'sockets': {'max': 4, 'min': 4}}}, 'type_filters': {'filters': {'category': {'option': 'armour.gloves'}, 'rarity': {'option': 'nonunique'}}}}, 'stats': [{'filters': [{'id': 'pseudo.pseudo_total_chaos_resistance', 'value': {'weight': 3.1638166455489}}, {'id': 'pseudo.pseudo_total_strength', 'value': {'weight': 0.70357712014198}}, {'id': 'explicit.stat_681332047', 'value': {'weight': 0.83615431636161}}, {'id': 'explicit.stat_3299347043', 'value': {'weight': 0.1164650519253}}, {'id': 'explicit.stat_1002362373', 'value': {'weight': 0.16916786138169}}], 'type': 'weight', 'value': {'min': 82.131597349115}}, {'filters': [{'id': 'implicit.stat_1661253443', 'value': {'min': 2}}, {'id': 'implicit.stat_4274080377', 'value': {'min': 3}}], 'type': 'and'}, {'filters': [], 'type': 'not'}], 'status': {'option': 'available'}}, 'scope': 'bounded_native_offline_gloves', 'selectedCount': 5}
    def test_native_explicit_enabled_filters(self):
        q=self.query(); self.assertEqual(validate_query(q),q)
    def test_native_implicit_enabled_filters(self):
        q=self.query()
        for group in q['query']['filters'].values(): group.pop('disabled',None)
        self.assertEqual(validate_query(q),q)
    def test_disabled_filter_rejected(self):
        for value in (True,0,None,'false'):
            q=self.query();q['query']['filters']['misc_filters']['disabled']=value
            with self.subTest(value=value), self.assertRaises(ServiceError): validate_query(q)
    def test_extra_filter_field_rejected(self):
        q=self.query();q['query']['filters']['misc_filters']['extra']=False
        with self.assertRaises(ServiceError):validate_query(q)
    def test_wrong_filter_rejected(self):
        q=self.query();q['query']['filters']['misc_filters']['filters']['mirrored']=True
        with self.assertRaises(ServiceError):validate_query(q)
    def test_wrong_filter_type_rejected(self):
        q=self.query();q['query']['filters']['misc_filters']['filters']['mirrored']=0
        with self.assertRaises(ServiceError):validate_query(q)
    def service(self):
        import threading
        from ai_native_service import NativeService
        class Process:
            def poll(self):return None
        s=NativeService.__new__(NativeService);s.lock=threading.RLock();s.cancelled=threading.Event();s.inflight=threading.Event();s.state='busy';s.reason=None;s.process=Process();return s
    def test_accept_ready(self):
        s=self.service();s.inflight.set()
        with s.lock:s._accept('ready')
        self.assertEqual(s.state,'ready');self.assertFalse(s.inflight.is_set())
    def test_cancelled_result_not_accepted(self):
        s=self.service();s.cancelled.set();s.state='cancelled';s.reason='cancelled'
        with s.lock,self.assertRaises(ServiceError):s._accept('ready')
        self.assertEqual(s.state,'cancelled')
    def test_expired_result_not_accepted(self):
        s=self.service();s.state='blocked';s.reason='context_expired'
        with s.lock,self.assertRaises(ServiceError):s._accept('ready')
        self.assertEqual(s.state,'blocked')
    def test_dead_worker_not_ready(self):
        s=self.service();s.process.poll=lambda:0
        with s.lock,self.assertRaises(ServiceError):s._accept('ready')
        self.assertEqual(s.state,'busy')
    def test_closed_terminal_cancel(self):
        s=self.service();s.state='closed';s.cancel()
        self.assertFalse(s.cancelled.is_set());self.assertEqual(s.state,'closed')


class PrivateChannelTests(unittest.TestCase):
    def test_transient_sharing_retries(self):
        from ai_native_service import private_file
        from unittest.mock import patch
        e=PermissionError(13,'simulated');e.winerror=32
        calls=[];retries=[]
        def fn():
            calls.append(1)
            if len(calls)<3:raise e
            return 42
        with patch('ai_native_service.time.sleep'):
            self.assertEqual(private_file('result_remove',fn,on_retry=retries.append),42)
        self.assertEqual(len(calls),3);self.assertEqual(retries,['result_remove']*2)
    def test_persistent_denial_bounded(self):
        from ai_native_service import private_file,PrivateFileError
        from unittest.mock import patch
        e=PermissionError(13,'simulated');e.winerror=5
        calls=[]
        def fn():calls.append(1);raise e
        with patch('ai_native_service.time.sleep'), self.assertRaises(PrivateFileError) as err:
            private_file('request_replace',fn)
        self.assertEqual(len(calls),10);self.assertEqual(err.exception.attempts,10)
        self.assertEqual(err.exception.winerror,5);self.assertEqual(err.exception.operation,'request_replace')
    def test_unrelated_os_error_not_retried(self):
        from ai_native_service import private_file,PrivateFileError
        e=OSError(28,'disk full');calls=[]
        def fn():calls.append(1);raise e
        with self.assertRaises(PrivateFileError):private_file('temp_write',fn)
        self.assertEqual(calls,[1])
    def test_cancel_during_file_retry(self):
        from ai_native_service import private_file
        from unittest.mock import patch
        e=PermissionError(13,'simulated');e.winerror=33;calls=[]
        def fn():calls.append(1);raise e
        def check():
            if calls:raise ServiceError('cancelled')
        with patch('ai_native_service.time.sleep'),self.assertRaisesRegex(ServiceError,'^cancelled$'):
            private_file('busy_read',fn,check=check)
        self.assertEqual(calls,[1])
    def test_deadline_blocks_file_operation(self):
        from ai_native_service import private_file
        with self.assertRaisesRegex(ServiceError,'^timeout$'):
            private_file('result_read',lambda:self.fail('must not read'),deadline=0)
    def test_atomic_replace_retry_keeps_exact_bytes(self):
        from ai_native_service import atomic
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from unittest.mock import patch
        import os
        real=os.replace;e=PermissionError(13,'simulated');e.winerror=32;calls=[]
        def replace(a,b):
            calls.append(a.read_bytes())
            if len(calls)==1:raise e
            return real(a,b)
        with TemporaryDirectory() as d:
            p=Path(d)/'service-request.json';p.write_bytes(b'old')
            with patch('ai_native_service.os.replace',side_effect=replace),patch('ai_native_service.time.sleep'):
                atomic(p,b'new')
            self.assertEqual(p.read_bytes(),b'new');self.assertEqual(calls,[b'new',b'new']);self.assertFalse(p.with_suffix('.tmp').exists())
    def test_stale_temp_not_overwritten(self):
        from ai_native_service import atomic,PrivateFileError
        from pathlib import Path
        from tempfile import TemporaryDirectory
        with TemporaryDirectory() as d:
            p=Path(d)/'service-request.json';p.write_bytes(b'old');p.with_suffix('.tmp').write_bytes(b'stale')
            with self.assertRaises(PrivateFileError):atomic(p,b'new')
            self.assertEqual(p.read_bytes(),b'old');self.assertEqual(p.with_suffix('.tmp').read_bytes(),b'stale')
    def test_reply_read_and_remove_retry_without_replay(self):
        from ai_native_service import NativeService
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from unittest.mock import patch
        import threading,time
        real_unlink=Path.unlink;e=PermissionError(13,'simulated');e.winerror=32;calls=[]
        def unlink(p,*a,**kw):
            calls.append(p.name)
            if len(calls)==1:raise e
            return real_unlink(p,*a,**kw)
        with TemporaryDirectory() as d:
            s=NativeService.__new__(NativeService);s.scratch=Path(d);s.cancelled=threading.Event();s.reason=None;s.fileRetries={}
            p=s.scratch/'service-result.json';p.write_bytes(b'{"sequence":1}')
            with patch.object(Path,'unlink',unlink),patch('ai_native_service.time.sleep'):
                self.assertEqual(s._wait(p.name,time.monotonic()+5),{'sequence':1})
            self.assertFalse(p.exists());self.assertEqual(s.fileRetries,{'result_remove':1});self.assertEqual(len(calls),2)
