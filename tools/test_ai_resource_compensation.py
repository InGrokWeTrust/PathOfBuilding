"""Synthetic bounded resource planning contracts; native runtime gated separately."""
import copy
import unittest
from unittest.mock import Mock
import ai_native_service as n
import ai_resource_compensation as c
from test_ai_equipment_replacement import fixture, RAW

GEM={'groupIndex':5,'gemIndex':1,'oldSkillId':'SupportVolatility','oldLevel':21,'oldQuality':20,'level':20,'quality':20,'gemId':'Metadata/Items/Gems/SupportGemLifetap'}
OPTION={'edit':{'gem':GEM},'addresses':['mana_activation'],'evidence':'existing native support identity; hypothesis only'}

def control():
    a,p,r=fixture();m=r['mechanics']['rows'][0];m.update(activation=0,manaException=0,sourceSlot=0,LifeCost=0,LifeUnreserved=100,unsupported=0)
    r['evidence']['AIGemResourceActivationMet']=0;r['dependencyChecks']['activation']=False;r['dependencyChecks']['mainManaException']=False
    return a,p,r

def combined(p):return {**p,'gem':copy.deepcopy(GEM)}

class ResourceContracts(unittest.TestCase):
    def test_valid_composition(self):
        a,p,r=control();n.validate_plan(c.OP,combined(p))
    def test_no_replacement(self):
        with self.assertRaises(n.ServiceError):n.validate_plan(c.OP,{'gem':GEM})
    def test_no_compensator(self):
        a,p,r=control()
        with self.assertRaises(n.ServiceError):n.validate_plan(c.OP,p)
    def test_legacy_combined_not_extended(self):
        a,p,r=control()
        with self.assertRaises(n.ServiceError):n.validate_plan('combined',combined(p))
    def test_no_second_item(self):
        a,p,r=control()
        with self.assertRaises(n.ServiceError):n.validate_plan(c.OP,{**combined(p),'item':{'kind':'life','value':100}})
    def test_funded_tree(self):
        a,p,r=control();n.validate_plan(c.OP,{**p,'tree':{'adds':[1],'removes':[2]}})
        with self.assertRaises(n.ServiceError):n.validate_plan(c.OP,{**p,'tree':{'adds':[1,2],'removes':[3]}})
    def test_no_buff_increase(self):
        a,p,r=control()
        with self.assertRaises(n.ServiceError):n.validate_plan(c.OP,{**p,'edits':[{'key':'multiplierSoulEater','old':45,'new':46}]})
    def test_mana_deficit(self):
        a,p,r=control();self.assertIn('mana_activation',c.deficits(a,r));self.assertEqual(c.resource_summary(r)['skills'][0]['nominalManaGap'],5)
    def test_exception_not_deficit(self):
        a,p,r=fixture();self.assertNotIn('mana_activation',c.deficits(a,r))
    def test_life_equality_not_affordable(self):
        a,p,r=control();r['mechanics']['rows'][0].update(LifeCost=100,LifeUnreserved=100);self.assertIn('life_activation',c.deficits(a,r))
    def test_unsupported_es_not_accepted(self):
        a,p,r=control();r['mechanics']['rows'][0].update(activation=-1,unsupported=1,ESCost=3,EnergyShield=100);s=c.resource_summary(r);self.assertEqual(s['skills'][0]['esPaymentStatus'],'not_certified');self.assertIn('unsupported_payment',c.deficits(a,r))
    def test_unknown_not_zero(self):
        a,p,r=control();self.assertIn('ESCost',c.resource_summary(r)['skills'][0]['missingCostFields'])
    def test_reservation_failure(self):
        a,p,r=control();r['evidence']['AIGemResourceReservationMet']=0;self.assertIn('reservation',c.deficits(a,r))
    def test_capability_loss(self):
        a,p,r=control();a['baseline']['conditions']['capabilities']['CanHaveSoulEater']=1;r['conditions']['capabilities']['CanHaveSoulEater']=0;self.assertIn('capability:CanHaveSoulEater',c.deficits(a,r))
    def test_config_reduction_requires_loss(self):
        a,p,r=control();a['baseline']['conditions']['capabilities']['CanHaveSoulEater']=1;a['baseline']['inputs']['multiplierSoulEater']=45;r['inputs']['multiplierSoulEater']=45;r['conditions']['capabilities']['CanHaveSoulEater']=0
        q=c.proposals(a,p,r,[OPTION])[0];self.assertEqual(q['plan']['edits'],[{'key':'multiplierSoulEater','old':45,'new':0}]);self.assertEqual(q['addresses'],['mana_activation'])
    def test_not_propose_without_deficit(self):
        a,p,r=fixture();self.assertEqual(c.proposals(a,p,r,[OPTION]),[])
    def test_dedup_proposals(self):
        a,p,r=control();self.assertEqual(len(c.proposals(a,p,r,[OPTION,OPTION])),1)
    def test_wrong_purpose(self):
        a,p,r=control();self.assertEqual(c.proposals(a,p,r,[{**OPTION,'addresses':['reservation']}]),[])
    def test_unsupported_payment_remains_unknown(self):
        a,p,r=control();s=copy.deepcopy(r);s['mechanics']['rows'][0].update(activation=-1,unsupported=1);s['evidence']['AIGemResourceActivationMet']=-1;x=c.describe(a,combined(p),r,s);self.assertFalse(x['activationRestored']);self.assertIn('unsupported_payment',x['remainingResourceDeficits'])
    def test_activation_not_equivalence(self):
        a,p,r=control();s=copy.deepcopy(r);s['mechanics']['rows'][0].update(activation=1,ManaCost=0,LifeCost=10);s['evidence']['AIGemResourceActivationMet']=1;s['dependencyChecks']['activation']=True;s['metrics']['CombinedDPS']*=.5
        x=c.describe(a,combined(p),r,s);self.assertTrue(x['activationRestored']);self.assertFalse(x['configuredAxesMet']);self.assertFalse(x['fullEquivalenceEstablished']);self.assertFalse(x['recommendationEligible']);self.assertFalse(x['configuredThresholdsMet']);self.assertFalse(x['originalMechanicIdentityPreserved'])
    def test_independent_axes(self):
        a,p,r=control();s=copy.deepcopy(r);s['metrics']['CombinedDPS']*=2;s['metrics']['TotalEHP']*=.9;x=c.describe(a,combined(p),r,s);self.assertFalse(x['configuredAxesMet'])
    def test_rejected_not_recovery(self):
        a,p,r=control();x=c.describe(a,combined(p),r,dict(status='rejected',reason=133,cpuMs=1,preservation=7,unchanged=True));self.assertNotIn('activationRestored',x);self.assertFalse(x['configuredThresholdsMet'])
    def test_preservation_mandatory(self):
        a,p,r=control();s=copy.deepcopy(r);s['preservation']=6
        with self.assertRaises(n.ServiceError):c.describe(a,combined(p),r,s)
    def test_no_mutation(self):
        a,p,r=control();old=copy.deepcopy((a,p,r,OPTION));c.proposals(a,p,r,[OPTION]);c.describe(a,combined(p),r,r);self.assertEqual((a,p,r,OPTION),old)
    def test_no_raw_in_result(self):
        a,p,r=control();self.assertNotIn(RAW,str(c.describe(a,combined(p),r,r)))
    def test_wrong_item_digest(self):
        a,p,r=control();s=copy.deepcopy(r);s['equipmentEvidence']['itemSHA256']='f'*64
        with self.assertRaises(n.ServiceError):c.describe(a,combined(p),r,s)
    def test_unsupported_requires_review_even_if_metrics_met(self):
        a,p,r=control();s=copy.deepcopy(r);s['mechanics']['rows'][0].update(activation=-1,unsupported=1);x=c.describe(a,combined(p),r,s);self.assertTrue(x['configuredAxesMet']);self.assertFalse(x['configuredThresholdsMet'])
    def test_limited_dispatch(self):
        a,p,r=control();s=Mock();s.state='ready';s.ready=a;s.identity={'inputSHA256':'a'*64};s.sequence=0
        def req(*args,**kwargs):s.sequence+=1;return {'row':copy.deepcopy(r)}
        s.request.side_effect=req;expected={'inputSHA256':'a'*64,**{k:a['baseline']['metrics'][k] for k in ('CombinedDPS','TotalEHP')}}
        session=c.CompensationSession(s,expected);session.measure('Weapon 2',RAW);q=session.propose([OPTION])[0];session.evaluate(q)
        with self.assertRaises(n.ServiceError):session.evaluate(q)
        self.assertEqual(s.request.call_count,2)
    def test_unissued_option_not_dispatched(self):
        a,p,r=control();s=Mock();s.state='ready';s.ready=a;s.identity={'inputSHA256':'a'*64};s.sequence=0
        def req(*args,**kwargs):s.sequence+=1;return {'row':copy.deepcopy(r)}
        s.request.side_effect=req;session=c.CompensationSession(s,{'inputSHA256':'a'*64,**{k:a['baseline']['metrics'][k] for k in ('CombinedDPS','TotalEHP')}});session.measure('Weapon 2',RAW)
        with self.assertRaises(n.ServiceError):session.evaluate(c.proposals(a,p,r,[OPTION])[0])
        self.assertEqual(s.request.call_count,1)
