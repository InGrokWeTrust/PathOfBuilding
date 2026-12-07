"""N3.2 contracts using synthetic model receipts and real native plan validator."""
import copy
import unittest
from unittest.mock import patch
import ai_hypothesis_engine as h
import ai_mechanical_model as m
import ai_native_service as service
from test_ai_mechanical_model import receipt, edge, graph


def fixture(*, rage=True, soul=False, shock=False, life=False, extras=(), gaps=()):
    r,i,expected=receipt(); b=r['baseline']; a=r['assessment']
    b['inputs']={}; c=b['conditions'];c.update(flags={},stats={},capabilities={},sourceEvidence={})
    if rage:
        b['inputs']['multiplierRage']=111;c['stats']['Rage']=40;c['capabilities']['CanGainRage']=1;c['sourceEvidence']['CanGainRage']={'tree':2}
    if soul:
        b['inputs']['multiplierSoulEater']=45;c['capabilities']['CanHaveSoulEater']=1;c['sourceEvidence']['CanHaveSoulEater']={'equipment':1}
    if shock:
        b['inputs'].update(conditionShockEffect=50,conditionEnemyShocked=True);c['stats']['CurrentShock']=50;c['flags']['enemy:Shocked']=1
    g=graph();g['gaps']=list(gaps);g['edges'].extend(copy.deepcopy(list(extras)))
    if life:
        g['entities'] += [{'id':'equipment:Gloves:7','kind':'equipment'},{'id':'subsystem:defence:Life:BASE','kind':'subsystem'}]
        g['edges'].append(edge(id='defence_modifier:1',kind='defence_evidence',sources=['equipment:Gloves:7'],target='subsystem:defence:Life:BASE',state='observed',evidenceLevel='native_evaluated',evidence=['treeDefence.modifiers:1'],roles=['defensive_scaling']))
        a['dependencies']['treeDefence']={'modifiers':[dict(source='equipment',slot='Gloves',kind='Life',type='BASE',value=129,id=7)]}
    return m.build_model(r,g,i,'e'*64,expected,m.capability_boundaries(service))


def rehash(x):
    b=x['nativeEvidence']['baseline'];a=x['nativeEvidence']['assessment'];x['baselineEvidenceSHA256']=m.fingerprint({k:v for k,v in b.items() if k!='cpuMs'});x['assessmentSHA256']=m.fingerprint(a)
    return x


def run(x=None,limit=8):return h.generate(fixture() if x is None else x,service,limit=limit)
def keys(r,section='ready'):return [v['key'] for v in r[section]]

class HypothesisTests(unittest.TestCase):
    def test_config_proposal_uses_config_not_effective_value(self):
        r=run();self.assertEqual(r['ready'][0]['plan']['plan']['edits'],[dict(key='multiplierRage',old=111,new=20)])
    def test_no_fixed_queue(self):self.assertEqual(run(fixture(rage=False))['readyCount'],0)
    def test_zero_effective(self):
        x=fixture();x['nativeEvidence']['baseline']['conditions']['stats']['Rage']=0;self.assertEqual(run(rehash(x))['readyCount'],0)
    def test_effective_at_target(self):
        x=fixture();x['nativeEvidence']['baseline']['conditions']['stats']['Rage']=20;self.assertEqual(run(rehash(x))['readyCount'],0)
    def test_missing_capability(self):
        x=fixture();x['nativeEvidence']['baseline']['conditions']['capabilities']['CanGainRage']=0;self.assertEqual(run(rehash(x))['readyCount'],0)
    def test_wrong_configured_value(self):
        x=fixture();x['nativeEvidence']['baseline']['inputs']['multiplierRage']=40;self.assertEqual(run(rehash(x))['readyCount'],0)
    def test_new_evidence_changes_selection(self):
        a=run(fixture(rage=False,soul=True));b=run(fixture(rage=True,soul=False));self.assertNotEqual(keys(a),keys(b))
    def test_soul_eater_not_stack_claim(self):
        r=run(fixture(rage=False,soul=True));self.assertEqual(r['ready'][0]['key'],'condition:multiplierSoulEater');self.assertEqual(r['ready'][0]['uptime'],'unverified');self.assertIn('baseline.conditions.capabilities.CanHaveSoulEater',r['ready'][0]['nativeEvidencePaths'])
    def test_shock_overlap_not_two_tests(self):
        r=run(fixture(rage=False,shock=True));self.assertEqual(keys(r),['condition:conditionShockEffect'])
    def test_shock_fallback(self):
        x=fixture(rage=False,shock=True);x['nativeEvidence']['baseline']['inputs'].pop('conditionShockEffect');self.assertEqual(keys(run(rehash(x))),['condition:conditionEnemyShocked'])
    def test_glove_evidence_required(self):self.assertNotIn('gloves:flat_life',keys(run()))
    def test_glove_native_schema(self):
        r=run(fixture(life=True));self.assertIn('gloves:flat_life',keys(r));self.assertEqual(next(v for v in r['ready'] if v['key']=='gloves:flat_life')['plan']['plan'],{'item':{'kind':'life','value':100}})
    def test_wrong_glove_roll(self):
        x=fixture(life=True);x['nativeEvidence']['assessment']['dependencies']['treeDefence']['modifiers'][0]['value']=100;self.assertNotIn('gloves:flat_life',keys(run(rehash(x))))
    def test_ambiguous_glove_source(self):
        x=fixture(life=True);x['nativeEvidence']['assessment']['dependencies']['treeDefence']['modifiers'][0]['slot']='Helmet';self.assertNotIn('gloves:flat_life',keys(run(rehash(x))))
    def test_preserve_function_deferred(self):
        r=run();v=next(v for v in r['deferred'] if v['kind']=='preserve_function');self.assertIsNone(v['plan']);self.assertIn('mana',v['compensationDirections'][1]);self.assertTrue(v['dependencyRiskEdgeIds'])
    def test_attribution_grouped(self):
        es=[edge(id='scale:'+str(i),kind='scaling_evidence',sources=[],state='observed',evidenceLevel='native_evaluated',roles=[]) for i in range(3)];r=run(fixture(extras=es));v=next(v for v in r['deferred'] if v['kind']=='resolve_attribution');self.assertEqual(len(v['edgeIds']),3);self.assertIsNone(v['plan'])
    def test_relationship_grouped(self):
        es=[edge(id='ring:'+str(i),kind='ring_reflection',state='observed',roles=['cross_item_dependency']) for i in range(2)];r=run(fixture(extras=es));v=next(v for v in r['deferred'] if v['kind']=='dependency_relationship');self.assertEqual(len(v['edgeIds']),2)
    def test_unknown_is_not_ready(self):
        r=run(fixture(extras=[edge(id='bad',state='conflict')]));self.assertIn('unknown:bad',keys(r,'deferred'));self.assertNotIn('unknown:bad',keys(r))
    def test_gap_question(self):self.assertIn('gap:condition:missing',keys(run(fixture(gaps=['condition:missing'])),'deferred'))
    def test_uptime_independent(self):
        r=run(fixture(extras=[edge(id='flask',kind='configured_flask',state='observed',roles=[])]));self.assertIn('sustainability_question',[v['kind'] for v in r['deferred']]);self.assertEqual(r['uptime'],'unverified')
    def test_scaling_not_savings_claim(self):
        r=run(fixture(life=True));v=next(v for v in r['deferred'] if v['kind']=='replacement_opportunity');self.assertEqual(v['costStatus'],'unknown');self.assertFalse(v['recommendationEligible'])
    def test_prioritise_evidence(self):
        r=run(fixture(life=True));self.assertEqual(keys(r)[0],'gloves:flat_life');self.assertGreater(r['ready'][0]['priority']['score'],r['ready'][1]['priority']['score'])
    def test_bound(self):
        r=run(fixture(life=True,soul=True,shock=True),1);self.assertEqual(len(r['ready']),1);self.assertEqual(r['readyOmitted'],r['readyCount']-1);self.assertEqual(r['deferredOmitted'],r['deferredCount']-1)
    def test_invalid_limit(self):
        for v in (0,33,True):
            with self.assertRaises(m.ModelError):run(limit=v)
    def test_deterministic(self):self.assertEqual(run(),run())
    def test_no_mutation(self):
        x=fixture(life=True);old=copy.deepcopy(x);r=run(x);r['benchmark']['CombinedDPS']=1;r['ready'][0]['plan'].clear();self.assertEqual(x,old)
    def test_no_dispatch(self):
        with patch.object(service.NativeService,'request',side_effect=AssertionError('dispatch')) as p:
            r=run(fixture(life=True,soul=True));p.assert_not_called();self.assertEqual(r['experimentsExecuted'],0);self.assertFalse(r['marketAccess'])
    def test_validates_every_ready_plan(self):
        with patch.object(service,'validate_plan',wraps=service.validate_plan) as p:
            r=run(fixture(life=True,soul=True,shock=True),limit=1);self.assertEqual(p.call_count,r['readyCount'])
    def test_model_authority_guard(self):
        x=fixture();x['authoritativeTargets']=True
        with self.assertRaises(m.ModelError):run(x)
    def test_stale_evidence(self):
        x=fixture();x['nativeEvidence']['baseline']['conditions']['stats']['Rage']=35
        with self.assertRaises(m.ModelError):run(x)
    def test_model_benchmark_guard(self):
        x=fixture();x['benchmark']['CombinedDPS']=1
        with self.assertRaises(m.ModelError):run(x)
    def test_capability_drift(self):
        x=fixture();x['capabilityBoundaries']['arbitraryEquipment']=True
        with self.assertRaises(m.ModelError):run(x)
    def test_classification_tampering(self):
        x=fixture();x['graph']['edges'][0]['preserveFunction']=False
        with self.assertRaises(m.ModelError):run(x)
    def test_source_context_binding(self):
        x=fixture();a=run(x);x['identity']['sourceCommit']='f'*40;x['knowledgeKey']=m.fingerprint(x['identity']);b=run(x);self.assertNotEqual(a['modelBinding'],b['modelBinding']);self.assertNotEqual(a['ready'][0]['id'],b['ready'][0]['id'])
    def test_summary_no_raw_graph(self):
        s=h.summary(run());self.assertNotIn('graph',s);self.assertNotIn('nativeEvidence',s);self.assertEqual(s['ready'][0]['evidenceEdges'],0)
