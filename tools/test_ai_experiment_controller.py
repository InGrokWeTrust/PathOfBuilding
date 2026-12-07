"""N3.3 synthetic controller contracts; actual native execution is gated separately."""
import copy
import unittest
from unittest.mock import patch
import ai_experiment_controller as c
import ai_native_service as n
import ai_mechanical_model as m
import ai_hypothesis_engine as h
from test_ai_hypothesis_engine import fixture, rehash


def model(**kw):
    x=fixture(**kw);b=x['nativeEvidence']['baseline'];b['evidence'].update(AIResourceSkillCount=1,AIResourceCalculatedCount=1)
    b['mechanics']={'complete':1,'rows':[{'main':1,'activation':1,'ManaCost':15,'ManaCostPayablePool':10,'manaException':1,'sourceSlot':2}]}
    b['dependencyChecks']={k:True for k in ('CanGainRage','CanHaveSoulEater','CanWither','mainManaException','activation','changedSupport')}
    b['conditions']['issues']=[];b['nativeTradeScore']=100
    return rehash(x)


class Session:
    def __init__(self,x,rows=()):
        self.ready=copy.deepcopy(x['nativeEvidence']);self.identity={'version':1,'context':'a'*32,**{k:x['identity'][k] for k in ('sourceCommit','engineTree','inputSHA256')}}
        self.sequence=0;self.state='ready';self.calls=[];self.rows=list(rows)
    def check_owner(self):pass
    def verify_context(self):pass
    def request(self,op,plan,candidate_id,timeout):
        self.calls.append((op,copy.deepcopy(plan),timeout));self.sequence+=1
        n.validate_plan(op,plan)
        row=self.rows.pop(0) if self.rows else copy.deepcopy(self.ready['baseline'])
        if isinstance(row,Exception):raise row
        return {**self.identity,'sequence':self.sequence,'candidateId':candidate_id,'operation':op,'row':row,'authoritativeTargets':False,'recommendationEligible':False,'marketNetwork':'disabled'}


def historical(x,key=None):
    candidates=h.generate(x,n)['ready'];hyp=next(q for q in candidates if key is None or q['key']==key)
    metrics=copy.deepcopy(x['metrics']);metrics['CombinedDPS']*=.8
    return dict(context=c.context_key(x),proposal=hyp['plan'],metrics=metrics,receiptSHA256='f'*64,sourceCommit='a'*40,recordId='fixture',preservation=7)


class ControllerTests(unittest.TestCase):
    def test_no_supported(self):
        x=model(rage=False);s=Session(x);r=c.run(s,x);self.assertEqual(r['stopReason'],'no_supported_hypotheses');self.assertEqual(s.calls,[])
    def test_history_no_dispatch(self):
        x=model();s=Session(x);r=c.run(s,x,history=[historical(x)]);self.assertEqual(r['historicalReused'],1);self.assertEqual(s.calls,[]);self.assertEqual(r['stopReason'],'supported_hypotheses_resolved')
    def test_history_not_legality(self):
        x=model();r=c.run(Session(x),x,history=[historical(x)])['results'][0]['result'];self.assertEqual(r['mechanicalCompatibility'],'summary_only_not_revalidated');self.assertFalse(r['configuredThresholdsMet'])
    def test_stale_context(self):
        x=model();a=historical(x);a['context']='9'*64;r=c.run(Session(x),x,history=[a]);self.assertEqual(r['staleHistoryIgnored'],1);self.assertEqual(r['experimentsExecuted'],1)
    def test_duplicate_history(self):
        x=model();a=historical(x);r=c.run(Session(x),x,history=[a,a]);self.assertEqual(r['historicalReused'],1)
    def test_conflicting_history(self):
        x=model();a=historical(x);b=copy.deepcopy(a);b['metrics']['CombinedDPS']+=1
        with self.assertRaises(m.ModelError):c.run(Session(x),x,history=[a,b])
    def test_bad_history_preservation(self):
        x=model();a=historical(x);a['preservation']=6
        with self.assertRaises(m.ModelError):c.run(Session(x),x,history=[a])
    def test_plan_exact(self):
        x=model(life=True);a=historical(x,'gloves:flat_life');a['proposal']['plan']['item']['value']=101;r=c.run(Session(x),x,history=[a]);self.assertEqual(r['historicalReused'],0)
    def test_no_scope_escape(self):
        with self.assertRaises(m.ModelError):c.plan_key({'operation':'trade','plan':{}})
    def test_capability_plan_invalid(self):
        with self.assertRaises(n.ServiceError):c.plan_key({'operation':'itemisation','plan':{'item':{'kind':'life','value':130}}})
    def test_budget_zero(self):
        x=model();r=c.run(Session(x),x,max_experiments=0);self.assertEqual(r['stopReason'],'experiment_budget');self.assertEqual(r['experimentsExecuted'],0)
    def test_budget_one(self):
        x=model(soul=True,life=True);s=Session(x);r=c.run(s,x,max_experiments=1);self.assertEqual(r['experimentsExecuted'],1);self.assertEqual(r['remainingSupported'],2)
    def test_invalid_budget(self):
        x=model()
        with self.assertRaises(m.ModelError):c.run(Session(x),x,max_experiments=9)
    def test_priority_floor(self):
        x=model();r=c.run(Session(x),x,min_priority=32);self.assertEqual(r['stopReason'],'insufficient_priority');self.assertEqual(r['experimentsExecuted'],0)
    def test_time_budget(self):
        x=model();s=Session(x)
        with patch.object(c.time,'monotonic',side_effect=[0,21]):r=c.run(s,x)
        self.assertEqual(r['stopReason'],'time_budget');self.assertEqual(s.calls,[])
    def test_native_timeout_no_replay(self):
        x=model(soul=True);s=Session(x,[n.ServiceError('timeout')]);
        with self.assertRaises(n.ServiceError):c.run(s,x)
        self.assertEqual(len(s.calls),1)
    def test_rejected_stop(self):
        x=model(soul=True);s=Session(x,[dict(status='rejected',cpuMs=1,preservation=7,unchanged=True,reason=12)]);r=c.run(s,x);self.assertEqual(r['stopReason'],'native_compatibility_review');self.assertEqual(len(s.calls),1)
    def test_preservation_failure(self):
        x=model();row=copy.deepcopy(x['nativeEvidence']['baseline']);row['preservation']=6
        with self.assertRaises(n.ServiceError):c.run(Session(x,[row]),x)
    def test_independent_thresholds(self):
        x=model();row=copy.deepcopy(x['nativeEvidence']['baseline']);row['metrics']['CombinedDPS']*=2;row['metrics']['TotalEHP']*=.9;r=c.run(Session(x,[row]),x)['results'][0]['result'];self.assertTrue(r['meetsDPS']);self.assertFalse(r['meetsEHP']);self.assertFalse(r['configuredThresholdsMet'])
    def test_dependency_guard(self):
        x=model(soul=True);row=copy.deepcopy(x['nativeEvidence']['baseline']);row['dependencyChecks']['activation']=False;r=c.run(Session(x,[row]),x);self.assertEqual(r['stopReason'],'native_compatibility_review');self.assertFalse(r['results'][0]['result']['configuredThresholdsMet'])
    def test_main_activation(self):
        x=model();row=copy.deepcopy(x['nativeEvidence']['baseline']);row['mechanics']['rows'][0]['activation']=0;r=c.run(Session(x,[row]),x);self.assertEqual(r['results'][0]['result']['mechanicalCompatibility'],'native_checks_failed')
    def test_conditions_changed(self):
        x=model();row=copy.deepcopy(x['nativeEvidence']['baseline']);row['conditions']['stats']['Rage']=20;r=c.run(Session(x,[row]),x)['results'][0]['result'];self.assertEqual(r['conditionChanges']['stats']['Rage'],{'before':40,'after':20});self.assertEqual(r['uptime'],'unverified')
    def test_recommendation_never(self):
        x=model();r=c.run(Session(x),x);self.assertTrue(r['results'][0]['result']['configuredThresholdsMet']);self.assertFalse(r['results'][0]['result']['recommendationEligible']);self.assertFalse(r['recommendationEligible'])
    def test_context_changes(self):
        x=model();a=c.context_key(x);x['identity']['engineIdentity']='9'*64;x['knowledgeKey']=m.fingerprint(x['identity']);self.assertNotEqual(c.context_key(x),a)
    def test_context_commit_only(self):
        x=model();a=c.context_key(x);x['identity']['sourceCommit']='9'*40;x['identity']['engineTree']='8'*40;x['knowledgeKey']=m.fingerprint(x['identity']);self.assertEqual(c.context_key(x),a)
    def test_context_assessment(self):
        x=model();a=c.context_key(x);x['nativeEvidence']['assessment']['extra']='changed';self.assertNotEqual(c.context_key(rehash(x)),a)
    def test_session_identity(self):
        x=model();s=Session(x);s.identity['inputSHA256']='9'*64
        with self.assertRaises(m.ModelError):c.run(s,x)
    def test_session_not_fresh(self):
        x=model();s=Session(x);s.sequence=1
        with self.assertRaises(m.ModelError):c.run(s,x)
    def test_session_evidence(self):
        x=model();s=Session(x);s.ready['baseline']['metrics']['Life']+=1
        with self.assertRaises(m.ModelError):c.run(s,x)
    def test_inputs_immutable(self):
        x=model();s=Session(x);before=copy.deepcopy(x);ready=copy.deepcopy(s.ready);c.run(s,x);self.assertEqual(x,before);self.assertEqual(s.ready,ready)
    def test_adaptive_rank(self):
        x=model(soul=True,life=True);q=h.generate(x,n)['ready'];life=next(a for a in q if a['key']=='gloves:flat_life');rage=next(a for a in q if a['key']=='condition:multiplierRage');r={'status':'measured','ratios':{'CombinedDPS':.8,'TotalEHP':1}}
        self.assertEqual(c.rank(life,[(rage,r)])[1],2);self.assertEqual(c.rank(rage,[(rage,r)])[1],0)
    def test_result_changes_order(self):
        # Rage (14) and Soul Eater (14) vs Fortification (13): after a
        # material Rage loss, a distinct defence investigation moves ahead.
        x=model(soul=True);b=x['nativeEvidence']['baseline'];b['inputs']['buffFortification']=True;b['conditions']['stats']['FortificationStacks']=20;rehash(x)
        row=copy.deepcopy(b);row['metrics']['CombinedDPS']*=.8
        r=c.run(Session(x,[row]),x,max_experiments=2);self.assertEqual([v['key'] for v in r['results']],['condition:multiplierRage','condition:buffFortification'])
        r=c.run(Session(x),x,max_experiments=2);self.assertEqual([v['key'] for v in r['results']],['condition:multiplierRage','condition:multiplierSoulEater'])
    def test_no_duplicate_dispatch(self):
        x=model(life=True,soul=True,shock=True);s=Session(x);c.run(s,x,max_experiments=8);self.assertEqual(len({m.fingerprint([o,p]) for o,p,_ in s.calls}),len(s.calls))
    def test_wrong_reply_identity(self):
        x=model();s=Session(x);orig=s.request
        def bad(*a,**kw):r=orig(*a,**kw);r['context']='0'*32;return r
        s.request=bad
        with self.assertRaises(m.ModelError):c.run(s,x)
