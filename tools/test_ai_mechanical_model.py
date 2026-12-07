"""Synthetic projection contracts, not native calculation tests."""
import copy
import unittest
import ai_mechanical_model as m

def edge(**kw):
    return dict({'id':'mana:1','kind':'mana_exception','sources':['weapon'],'target':'skill','state':'applied','evidenceLevel':'corroborated_native','evidence':['graph.edges:1'],'roles':['build_enabling_provisional']},**kw)
def graph(e=None):
    return {'version':1,'coverage':'partial','uptime':'unverified','sectionsComplete':False,'socketNonGemZero':0,'socketDiagnostics':{},'entities':[{'id':'weapon','kind':'equipment'},{'id':'skill','kind':'skill'}],'edges':[e or edge()],'gaps':['conditions:unavailable']}

class ModelTests(unittest.TestCase):
    def test_provisional(self):
        r=m.project_graph(graph())['edges'][0]; self.assertTrue(r['preserveFunction']);self.assertEqual(r['causalStatus'],'not_tested');self.assertEqual(r['replacementEligibility'],'unverified')
    def test_unknown(self):
        for s in ('unresolved','conflict'):
            r=m.project_graph(graph(edge(state=s)))['edges'][0];self.assertEqual(r['mechanicalClass'],'unknown');self.assertFalse(r['preserveFunction'])
    def test_inactive(self):
        for s in ('absent','disabled','not_applicable'):
            self.assertEqual(m.project_graph(graph(edge(state=s)))['edges'][0]['mechanicalClass'],'inactive_or_not_applicable')
    def test_no_corroboration(self):
        self.assertFalse(m.project_graph(graph(edge(evidenceLevel='native_inventory')))['edges'][0]['preserveFunction'])
    def test_no_source(self):
        self.assertFalse(m.project_graph(graph(edge(sources={})))['edges'][0]['preserveFunction'])
    def test_configured(self):
        self.assertEqual(m.project_graph(graph(edge(kind='configured_condition',state='observed',evidenceLevel='configured_observation')))['edges'][0]['mechanicalClass'],'conditional_observation')
    def test_scaling(self):
        self.assertEqual(m.project_graph(graph(edge(kind='scaling_evidence',state='observed',evidenceLevel='native_evaluated')))['edges'][0]['mechanicalClass'],'scaling_observed')
    def test_unattributed(self):
        self.assertEqual(m.project_graph(graph(edge(kind='scaling_evidence',sources={},state='observed',evidenceLevel='native_evaluated')))['edges'][0]['mechanicalClass'],'unattributed_scaling')
    def test_aggregate(self):
        self.assertEqual(m.project_graph(graph(edge(kind='scaling_aggregate',sources={},state='observed',evidenceLevel='derived_aggregate')))['edges'][0]['mechanicalClass'],'scaling_observed')
    def test_ring(self):
        self.assertEqual(m.project_graph(graph(edge(kind='ring_reflection',state='observed',roles=['cross_item_dependency'])))['edges'][0]['mechanicalClass'],'relationship_observed')
    def test_missing_source(self):
        with self.assertRaises(m.ModelError):m.project_graph(graph(edge(sources=['not_present'])))
    def test_missing_target(self):
        with self.assertRaises(m.ModelError):m.project_graph(graph(edge(target='not_present')))
    def test_missing_evidence(self):
        with self.assertRaises(m.ModelError):m.project_graph(graph(edge(evidence={})))
    def test_duplicate_edge(self):
        g=graph();g['edges']*=2
        with self.assertRaises(m.ModelError):m.project_graph(g)
    def test_duplicate_entity(self):
        g=graph();g['entities']*=2
        with self.assertRaises(m.ModelError):m.project_graph(g)
    def test_no_mutation(self):
        g=graph();before=copy.deepcopy(g);r=m.project_graph(g);r['edges'][0]['sources'].clear();self.assertEqual(g,before)
    def test_no_uptime_claim(self):
        g=graph();g['uptime']='verified'
        with self.assertRaises(m.ModelError):m.project_graph(g)
    def test_context_fingerprint(self):
        self.assertEqual(m.fingerprint({'a':1,'b':2}),m.fingerprint({'b':2,'a':1}));self.assertNotEqual(m.fingerprint({'a':1}),m.fingerprint({'a':2}))
    def test_nan(self):
        with self.assertRaises(ValueError):m.fingerprint({'value':float('nan')})
    def test_source_duplicates(self):
        with self.assertRaises(m.ModelError):m.project_graph(graph(edge(sources=['weapon','weapon'])))

def receipt():
    identity=dict(version=1,context='a'*32,sourceCommit='b'*40,engineTree='c'*40,inputSHA256='d'*64)
    metrics=dict(CombinedDPS=100,TotalEHP=200,Life=300,LifeUnreserved=300,Mana=50,ManaUnreserved=10,PhysicalMaximumHitTaken=100,ChaosMaximumHitTaken=100)
    a=dict(status='probe_ok',mode='EFFECTIVE',metrics={**metrics,'AIAssessmentPreservation':7,'AIAssessmentReferenceMet':1,'AIResourceSkillCount':1},context=dict(status='captured',assumptions='fixture'),dependencies=dict(status='captured'))
    b=dict(status='measured',preservation=7,unchanged=True,metrics=metrics,dependencyChecks={'fixture':True},evidence={k:1 for k in ('AttributeRequirementsMet','AIGemSocketsMet','AIGemMainSkillMet','AIGemItemsMet','AIGemResourceActivationMet','AIGemResourceReservationMet')},conditions=dict(uptime='unverified'),cpuMs=1)
    r={**identity,'status':'ready','authoritativeTargets':False,'recommendationEligible':False,'marketNetwork':'disabled','assessment':a,'baseline':b}
    return r,identity,dict(inputSHA256=identity['inputSHA256'],CombinedDPS=100,TotalEHP=200)

class ReceiptTests(unittest.TestCase):
    def build(self,r,i,e,engine='e'*64):return m.build_model(r,graph(),i,engine,e,{})
    def test_identity(self):
        r,i,e=receipt();x=self.build(r,i,e);self.assertEqual(x['benchmark'],e);self.assertFalse(x['authoritativeTargets']);self.assertEqual(x['causalExperiments'],0)
    def test_stale_reference(self):
        r,i,e=receipt();r['inputSHA256']='f'*64
        with self.assertRaises(m.ModelError):self.build(r,i,e)
    def test_stale_commit(self):
        r,i,e=receipt();r['sourceCommit']='f'*40
        with self.assertRaises(m.ModelError):self.build(r,i,e)
    def test_benchmark(self):
        r,i,e=receipt();e['CombinedDPS']=99
        with self.assertRaises(m.ModelError):self.build(r,i,e)
    def test_preservation(self):
        r,i,e=receipt();r['baseline']['preservation']=6
        with self.assertRaises(m.ModelError):self.build(r,i,e)
    def test_authority(self):
        r,i,e=receipt();r['authoritativeTargets']=True
        with self.assertRaises(m.ModelError):self.build(r,i,e)
    def test_condition_changed(self):
        r,i,e=receipt();x=self.build(r,i,e);r['assessment']['context']['assumptions']='another';y=self.build(r,i,e);self.assertNotEqual(x['knowledgeKey'],y['knowledgeKey'])
    def test_engine_changed(self):
        r,i,e=receipt();self.assertNotEqual(self.build(r,i,e)['knowledgeKey'],self.build(r,i,e,'f'*64)['knowledgeKey'])
    def test_transient_session(self):
        r,i,e=receipt();x=self.build(r,i,e);r['context']=i['context']='f'*32;r['baseline']['cpuMs']=5;y=self.build(r,i,e);self.assertEqual(x['knowledgeKey'],y['knowledgeKey']);self.assertEqual(x['baselineEvidenceSHA256'],y['baselineEvidenceSHA256'])
    def test_native_dependency(self):
        r,i,e=receipt();r['baseline']['dependencyChecks']['fixture']=False
        with self.assertRaises(m.ModelError):self.build(r,i,e)
    def test_input_immutable(self):
        r,i,e=receipt();old=copy.deepcopy(r);x=self.build(r,i,e);x['nativeEvidence']['baseline']['metrics']['Life']=0;self.assertEqual(r,old)
