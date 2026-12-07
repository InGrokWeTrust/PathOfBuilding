"""Synthetic contracts for compensation selection and dispatch, not native results."""
import copy
import unittest
from unittest.mock import patch
import ai_compensation as c
import ai_experiment_controller as ctrl
import ai_mechanical_model as m
import ai_native_service as n
from test_ai_experiment_controller import model as fixture, Session
from test_ai_mechanical_model import edge

GEM={'operation':'skill_gems','plan':{'gem':dict(groupIndex=5,gemIndex=2,oldSkillId='SupportIncreasedCriticalDamage',oldLevel=21,oldQuality=20,level=20,quality=20,gemId='same')}}
TREE={'operation':'passive_tree','plan':{'tree':{'adds':[476,30691],'removes':[6289,27119]}}}
ITEM={'operation':'itemisation','plan':{'item':{'kind':'life','value':100}}}

def model():
    x=fixture(life=True);x['graph']['entities'] += [{'id':'node:'+str(i),'kind':'passive'} for i in (6289,27119)]
    return x

def rec(x,p,dps,ehp,id):
    metrics=copy.deepcopy(x['metrics']);metrics.update(CombinedDPS=dps,TotalEHP=ehp)
    return dict(context=ctrl.context_key(x),proposal=copy.deepcopy(p),metrics=metrics,receiptSHA256='f'*64,sourceCommit='a'*40,recordId=id,preservation=7)

def records(x):return [rec(x,GEM,99,200,'gem'),rec(x,TREE,101,190,'tree'),rec(x,ITEM,100,199,'item')]
def row(x,dps=101,ehp=190):
    b=copy.deepcopy(x['nativeEvidence']['baseline']);b['metrics'].update(CombinedDPS=dps,TotalEHP=ehp);b['points']=dict(pointsAfter=123,pointsUsed=123,pointCeiling=123,refundsRequired=2,pointsAdded=2,confirmedFree=0);return b

class CompensationTests(unittest.TestCase):
    def test_directional_pair(self):
        x=model();q=c.discover(x,records(x));self.assertEqual(len(q['proposals']),1);self.assertEqual(q['proposals'][0]['directionalGainAxes'],['CombinedDPS']);self.assertEqual(q['proposals'][0]['compensatorAdverseAxes'],['TotalEHP'])
    def test_no_defensive_compensator(self):
        x=model();q=c.discover(x,records(x));self.assertIn('item',[r['anchor'] for r in q['deferred']])
    def test_evidence_changes_pairing(self):
        x=model();r=records(x);r[1]['metrics']['CombinedDPS']=100;self.assertFalse(c.discover(x,r)['proposals'])
    def test_not_cartesian(self):
        x=model();self.assertFalse(c.discover(x,records(x)[:1])['proposals'])
    def test_config_forbidden(self):
        with self.assertRaises(m.ModelError):c.plan_key({'operation':'combined','plan':{**ITEM['plan'],'edits':[dict(key='multiplierRage',old=111,new=20)]}})
    def test_invalid_native_plan(self):
        with self.assertRaises(n.ServiceError):c.plan_key({'operation':'itemisation','plan':{'item':{'kind':'life','value':130}}})
    def test_stale_record(self):
        x=model();r=records(x);r[1]['context']='9'*64;q=c.discover(x,r);self.assertEqual(q['staleHistoryIgnored'],1);self.assertFalse(q['proposals'])
    def test_conflict(self):
        x=model();r=records(x);other=copy.deepcopy(r[0]);other['metrics']['CombinedDPS']+=1
        with self.assertRaises(m.ModelError):c.discover(x,r+[other])
    def test_duplicate(self):
        x=model();r=records(x);self.assertEqual(c.discover(x,r+r)['historyCount'],3)
    def test_protected_passive(self):
        x=model();e=edge(id='grant',kind='ordinary_grant',sources=['node:6289'],state='observed',roles=[]);x['graph']['edges'].append({**e,'mechanicalClass':'relationship_observed','causalStatus':'not_tested','uptime':'unverified','preserveFunction':False,'replacementEligibility':'unverified','requiresReview':False});q=c.discover(x,records(x));self.assertFalse(q['proposals']);self.assertEqual(q['deferred'][0]['reason'],'protected_or_unmapped_dependency')
    def test_missing_removed_node(self):
        x=fixture();self.assertFalse(c.discover(x,records(x))['proposals'])
    def test_no_experiment_budget(self):
        x=model();s=Session(x);r=c.run(s,x,records(x),max_experiments=0);self.assertEqual(r['stopReason'],'experiment_budget');self.assertFalse(s.calls)
    def test_native_combination(self):
        x=model();s=Session(x,[row(x)]);r=c.run(s,x,records(x));self.assertEqual(r['experimentsExecuted'],1);self.assertEqual(s.calls[0][0],'combined');v=r['results'][0]['result'];self.assertTrue(v['meetsDPS']);self.assertFalse(v['meetsEHP']);self.assertFalse(v['configuredThresholdsMet']);self.assertEqual(v['recoveredAxes'],['CombinedDPS'])
    def test_both_thresholds(self):
        x=model();r=c.run(Session(x,[row(x,101,201)]),x,records(x));self.assertEqual(r['stopReason'],'configured_thresholds_met');self.assertFalse(r['recommendationEligible'])
    def test_points_required(self):
        x=model();b=row(x);b.pop('points');r=c.run(Session(x,[b]),x,records(x));self.assertEqual(r['stopReason'],'native_compatibility_review')
    def test_condition_changed(self):
        x=model();b=row(x);b['inputs']['multiplierRage']=20;r=c.run(Session(x,[b]),x,records(x));self.assertFalse(r['results'][0]['result']['checks']['configurationUnchanged'])
    def test_active_flag_lost(self):
        x=model();x['nativeEvidence']['baseline']['conditions']['flags']['player:Fortified']=1
        from test_ai_hypothesis_engine import rehash
        rehash(x);b=row(x);b['conditions']['flags']['player:Fortified']=0;r=c.run(Session(x,[b]),x,records(x));self.assertEqual(r['stopReason'],'native_compatibility_review')
    def test_native_failure_no_retry(self):
        x=model();s=Session(x,[n.ServiceError('timeout')]);
        with self.assertRaises(n.ServiceError):c.run(s,x,records(x))
        self.assertEqual(len(s.calls),1)
    def test_historical_combined_not_repeated(self):
        x=model();r=records(x);p=c.discover(x,r)['proposals'][0]['proposal'];r.append(rec(x,p,101,201,'combined'));s=Session(x);out=c.run(s,x,r);self.assertEqual(out['historicalCombinedReused'],1);self.assertFalse(s.calls);self.assertFalse(out['results'][0]['result']['configuredThresholdsMet'])
    def test_session_mismatch(self):
        x=model();s=Session(x);s.identity['inputSHA256']='9'*64
        with self.assertRaises(m.ModelError):c.run(s,x,records(x))
    def test_no_mutation(self):
        x=model();r=records(x);a=copy.deepcopy(x);b=copy.deepcopy(r);c.run(Session(x,[row(x)]),x,r);self.assertEqual(x,a);self.assertEqual(r,b)
    def test_time_limit(self):
        x=model();s=Session(x)
        with patch.object(c.time,'monotonic',side_effect=[0,21]):r=c.run(s,x,records(x))
        self.assertEqual(r['stopReason'],'time_budget');self.assertFalse(s.calls)
    def test_authority_guard(self):
        x=model();x['authoritativeTargets']=True
        with self.assertRaises(m.ModelError):c.discover(x,[])
