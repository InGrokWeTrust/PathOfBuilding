"""Synthetic contracts: no native engine or network starts here."""
import copy
import unittest
from unittest.mock import Mock
import ai_native_service as n
import ai_equipment_replacement as e
from test_ai_experiment_controller import model

RAW='Rarity: NORMAL\nSiege Axe\nSockets: G-B-W\nImplicits: 0'

def fixture():
    x=model();b=copy.deepcopy(x['nativeEvidence']['baseline']);a=copy.deepcopy(x['nativeEvidence']['assessment']);
    p=e.plan('Weapon 2',RAW);h=p['replacement']['itemSHA256'];
    a['dependencies'].update(graph={'items':[{'slot':'Weapon 2','itemId':23}]},expansion={'status':'partial','rows':[dict(kind='strength_flat',scope='actor',value=20,divisor=0,slot='Weapon 2',itemId=23)],'links':[],'issues':[],'strength':100},treeDefence={'status':'partial','modifiers':[dict(kind='Life',type='BASE',value=10,source='equipment',id=23,slot='Weapon 2')],'issues':[]})
    b['evidence']['AIGemSupportsMet']=1;b['conditions']['issues']={}
    ready={'status':'ready','authoritativeTargets':False,'recommendationEligible':False,'marketNetwork':'disabled','baseline':b,'assessment':a}
    r=copy.deepcopy(b);r['equipmentEvidence']=dict(slot='Weapon 2',itemSHA256=h,nativeItemId=999999,strength=80,scalingRows=[],defenceRows=[],ringLinks=[],scalingIssues=[],unparsedModifiers=0,coverage='partial_native_capture')
    r['evidence'].update(AIGemRequirementsMet=1,AIGemAttributesMet=1,AIGemActiveSkillsMet=1,AIGemTriggersMet=1)
    return ready,p,r

class ReplacementTests(unittest.TestCase):
    def test_all_ten_slots(self):
        self.assertEqual(len(n.EQUIPMENT_SLOTS),10)
        for slot in n.EQUIPMENT_SLOTS:n.validate_plan('equipment',e.plan(slot,RAW))
    def test_special_slot_rejected(self):
        for slot in ('Flask 1','Jewel 3','Weapon 1 Swap','Graft 1','Unknown'):
            with self.subTest(slot=slot),self.assertRaises(n.ServiceError):e.plan(slot,RAW)
    def test_no_combined_replacement(self):
        with self.assertRaises(n.ServiceError):n.validate_plan('combined',{**e.plan('Weapon 2',RAW),'tree':{'adds':[],'removes':[1]}})
    def test_no_trade_replacement(self):
        with self.assertRaises(n.ServiceError):n.validate_plan('trade',e.plan('Weapon 2',RAW))
    def test_raw_controls(self):
        for raw in (RAW+'\r',RAW+'\x00',RAW+'\t',RAW+'é',RAW+'\n'+'x'*8192):
            with self.subTest(raw=raw[:25]),self.assertRaises(n.ServiceError):e.plan('Weapon 2',raw)
    def test_unresolved(self):
        for raw in (RAW+'\n{custom}100% increased Damage',RAW+'\n{variant:1}x',RAW+'\n{range:0.5}x',RAW+'\nCustom Modifiers'):
            with self.assertRaises(n.ServiceError):e.plan('Weapon 2',raw)
    def test_bad_header(self):
        with self.assertRaises(n.ServiceError):e.plan('Weapon 2','Rarity: RELIC\nSiege Axe\nImplicits: 0')
    def test_digest_mismatch(self):
        p=e.plan('Weapon 2',RAW);p['replacement']['raw']+='\nx'
        with self.assertRaises(n.ServiceError):n.validate_plan('equipment',p)
    def test_no_extra_fields(self):
        p=e.plan('Weapon 2',RAW);p['replacement']['file']='somefile'
        with self.assertRaises(n.ServiceError):n.validate_plan('equipment',p)
    def test_legacy_glove_schema_unchanged(self):
        n.validate_plan('itemisation',{'item':{'kind':'life','value':100}})
        with self.assertRaises(n.ServiceError):n.validate_plan('itemisation',e.plan('Gloves',RAW))
    def test_lost_scaling_and_defence(self):
        a,p,r=fixture();s=e.describe(a,p,r);self.assertEqual(s['observedScalingDelta']['lost'][0]['value'],20);self.assertEqual(s['observedDefenceDelta']['lost'][0]['value'],10)
    def test_multiset_not_set(self):
        a={'kind':'Life','value':10};self.assertEqual(len(e.delta([a,a],[a],('kind','value'))['lost']),1)
    def test_thresholds_independent(self):
        a,p,r=fixture();r['metrics']['CombinedDPS']*=2;r['metrics']['TotalEHP']*=.99;s=e.describe(a,p,r)
        self.assertTrue(s['meetsDPS']);self.assertFalse(s['meetsEHP']);self.assertFalse(s['configuredThresholdsMet'])
    def test_no_full_equivalence_claim(self):
        a,p,r=fixture();s=e.describe(a,p,r);self.assertTrue(s['configuredThresholdsMet']);self.assertFalse(s['fullEquivalenceEstablished']);self.assertFalse(s['recommendationEligible'])
    def test_mana_exception_loss(self):
        a,p,r=fixture();r['dependencyChecks']['mainManaException']=False;r['mechanics']['rows'][0].update(manaException=0,sourceSlot=0,activation=0);s=e.describe(a,p,r)
        self.assertTrue(s['activationReviewRequired']);self.assertFalse(s['configuredThresholdsMet'])
    def test_changed_conditions(self):
        a,p,r=fixture();r['conditions']['flags']['player:Fortified']=1;s=e.describe(a,p,r);self.assertFalse(s['checks']['activeConditionFlagsPreserved']);self.assertTrue(s['conditionChanges']['flags'])
    def test_parse_unknown_not_accepted(self):
        a,p,r=fixture();r['equipmentEvidence']['unparsedModifiers']=1;self.assertFalse(e.describe(a,p,r)['configuredThresholdsMet'])
    def test_missing_scaling_section(self):
        a,p,r=fixture();r['equipmentEvidence']['scalingIssues']=['ring_copy'];self.assertFalse(e.describe(a,p,r)['configuredThresholdsMet'])
    def test_candidate_id_not_reference_id(self):
        a,p,r=fixture();r['equipmentEvidence']['nativeItemId']=23
        with self.assertRaises(n.ServiceError):e.describe(a,p,r)
    def test_wrong_response_digest(self):
        a,p,r=fixture();r['equipmentEvidence']['itemSHA256']='f'*64
        with self.assertRaises(n.ServiceError):e.describe(a,p,r)
    def test_foreign_source_rejected(self):
        a,p,r=fixture();r['equipmentEvidence']['defenceRows']=[dict(kind='Life',type='BASE',value=10,source='equipment',id=23,slot='Weapon 2')]
        with self.assertRaises(n.ServiceError):e.describe(a,p,r)
    def test_native_rejection_is_not_measurement(self):
        a,p,r=fixture();s=e.describe(a,p,dict(status='rejected',cpuMs=1,preservation=7,unchanged=True,reason=133));self.assertEqual(s['status'],'rejected');self.assertNotIn('metrics',s);self.assertFalse(s['configuredThresholdsMet'])
    def test_no_mutation(self):
        a,p,r=fixture();old=copy.deepcopy((a,p,r));e.describe(a,p,r);self.assertEqual((a,p,r),old)
    def test_dedup(self):
        a,p,r=fixture();session=Mock();session.state='ready';session.identity={'inputSHA256':'a'*64};session.ready=a;session.request.return_value={'row':r};expected={'inputSHA256':'a'*64,**{k:a['baseline']['metrics'][k] for k in ('CombinedDPS','TotalEHP')}};s=e.ReplacementSession(session,expected);s.evaluate('Weapon 2',RAW)
        with self.assertRaises(n.ServiceError):s.evaluate('Weapon 2',RAW)
        self.assertEqual(session.request.call_count,1)
    def test_no_config_change(self):
        a,p,r=fixture();r['inputs']['multiplierRage']=20;self.assertFalse(e.describe(a,p,r)['configuredThresholdsMet'])
    def test_no_raw_text_in_summary(self):
        a,p,r=fixture();self.assertNotIn(RAW,str(e.describe(a,p,r)))
    def test_empty_lua_object_arrays(self):
        a,p,r=fixture();r['equipmentEvidence'].update(scalingRows={},defenceRows={},ringLinks={},scalingIssues={});self.assertTrue(e.describe(a,p,r)['checks']['attributionSectionsAvailable'])
    def test_model_capability_accurate(self):
        import ai_mechanical_model as m
        c=m.capability_boundaries(n);self.assertEqual(c['fullItemReplacement']['slots'],sorted(n.EQUIPMENT_SLOTS));self.assertFalse(c['arbitraryEquipment']);self.assertFalse(c['fullItemReplacement']['combinedEquipment'])
