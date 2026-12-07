"""N3.2: read-only, deterministic evidence-driven hypothesis generation.

No executor, market lookup, cost prediction, approval or knowledge mutation.
Ready means schema-valid *proposal*, not native legality or measured impact.
Scores are ordinal investigation priorities, not estimated DPS/EHP or prices.
Call only with a model produced by the validated N3.1 adapter.
"""
from collections import Counter, defaultdict
from copy import deepcopy
import hashlib
import ai_mechanical_model as mm

VERSION = 1
# Semantic adapter for the existing native reduction allowlist. No values or
# experiment queue here: a rule is eligible only with matching configured input
# and current positive native evidence. Capability is not proof of uptime.
CONDITIONS = {
    'multiplierRage': ('stats','Rage','CanGainRage','damage'),
    'multiplierSoulEater': ('capabilities','CanHaveSoulEater','CanHaveSoulEater','damage'),
    'multiplierWitheredStackCount': ('flags','enemy:Withered','CanWither','damage'),
    'conditionShockEffect': ('stats','CurrentShock',None,'damage'),
    'buffFortification': ('stats','FortificationStacks',None,'defence'),
    'usePowerCharges': ('stats','PowerCharges',None,'damage'),
    'useFrenzyCharges': ('stats','FrenzyCharges',None,'damage'),
    'useEnduranceCharges': ('stats','EnduranceCharges',None,'defence'),
    'conditionOnConsecratedGround': ('flags','player:OnConsecratedGround',None,'recovery'),
    'conditionEnemyShocked': ('flags','enemy:Shocked',None,'damage'),
}
EDGE_KEYS = set('id kind sources target state evidenceLevel evidence roles'.split())
MAX_SHORTLIST = 32


def check(ok, code):
    if not ok:
        raise mm.ModelError(code)


def validate_model(model, service):
    """Validate the in-memory projection; not an authentication boundary."""
    check(model['version']==1 and model['coverage']=='partial' and model['uptime']=='unverified'
          and model['causalExperiments']==0 and all(model[k] is False for k in
          ('authoritativeTargets','recommendationEligible','marketConfirmed'))
          and model['approvalState']=='not_accessed','model_authority')
    i=model['identity']
    check(set(i)==set('version engineIdentity engineTree sourceCommit inputSHA256 assumptionsSHA256'.split())
          and i['version']==1 and all(mm.hexid(i[k],n) for k,n in
          [('engineIdentity',64),('engineTree',40),('sourceCommit',40),('inputSHA256',64),('assumptionsSHA256',64)])
          and model['knowledgeKey']==mm.fingerprint(i),'model_identity')
    a,b=(model['nativeEvidence'][k] for k in ('assessment','baseline'))
    check(model['assessmentSHA256']==mm.fingerprint(a) and model['baselineEvidenceSHA256']==mm.fingerprint({k:v for k,v in b.items() if k!='cpuMs'})
          and mm.hexid(model['graphSHA256'],64),'model_evidence')
    check(hashlib.sha256(a['context']['assumptions'].encode('utf-8')).hexdigest()==i['assumptionsSHA256'],'model_assumptions')
    check(model['metrics']==b['metrics'] and model['benchmark']['inputSHA256']==i['inputSHA256']
          and all(mm.finite(b['metrics'][k]) and b['metrics'][k]>0 and b['metrics'][k]==model['benchmark'][k] for k in ('CombinedDPS','TotalEHP')),'model_benchmark')
    check(b['status']=='measured' and b['preservation']==7 and b['unchanged'] is True and b['conditions']['uptime']=='unverified','model_preservation')
    check(model['capabilityBoundaries']==mm.capability_boundaries(service),'capability_drift')
    g=model['graph']
    raw={**g,'version':1,'coverage':'partial','uptime':'unverified','edges':[{k:e[k] for k in EDGE_KEYS} for e in g['edges']]}
    check(mm.project_graph(raw)==g,'graph_projection')
    # The Lua graph's original empty-object encoding is not reconstructible
    # from its normalised projection. Bind both identities, not a false hash match.
    return mm.fingerprint({'version':VERSION,'knowledgeKey':model['knowledgeKey'],
        'assessmentSHA256':model['assessmentSHA256'],'baselineEvidenceSHA256':model['baselineEvidenceSHA256'],
        'graphSHA256':model['graphSHA256'],'projectionSHA256':mm.fingerprint(g),
        'capabilitySHA256':mm.fingerprint(model['capabilityBoundaries'])})


def generate(model, service, *, limit=8):
    """Return bounded ranked queues of proposals and unresolved questions.

    No minimum count, no calls to NativeService.request, no automatic batch.
    Separate queues avoid promoting unsupported edits into executable plans.
    """
    check(type(limit) is int and 1<=limit<=MAX_SHORTLIST,'shortlist_limit')
    binding=validate_model(model,service)
    g=model['graph']; edges=g['edges']; by_id={e['id']:e for e in edges}
    kinds={e['id']:e['kind'] for e in g['entities']}
    related=defaultdict(set)
    for e in edges:
        # A changed component may be a dependency source OR a dependent.
        for src in set(e['sources'])|{e['target']}:
            related[src].add(e['id'])
    b=model['nativeEvidence']['baseline']; a=model['nativeEvidence']['assessment']
    c=b['conditions']; inputs=b['inputs']; hypotheses={}
    check(type(inputs) is dict and set(inputs)<=set(service.RULES),'configuration_inputs')
    check(all(type(c[k]) is dict for k in ('flags','stats','capabilities','sourceEvidence')),'condition_shape')

    def add(key, kind, question, refs, native, factors, compensation=(), plan=None, blocker=None):
        check(key not in hypotheses,'hypothesis_duplicate')
        ids=sorted(set(refs)); check(set(ids)<=set(by_id),'hypothesis_refs')
        refs_native=sorted(set(native)); check(ids or refs_native,'hypothesis_evidence')
        sources=sorted({s for eid in ids for s in by_id[eid]['sources']})
        linked={eid for s in sources for eid in related[s]}
        risks=sorted(eid for eid in linked|set(ids) if by_id[eid]['preserveFunction'] or
             by_id[eid]['mechanicalClass'] in ('unknown','conditional_observation','unattributed_scaling') or
             'cross_item_dependency' in by_id[eid]['roles'] or 'cross_system_dependency' in by_id[eid]['roles'])
        if plan is not None:
            check(blocker is None and plan['operation'] in ('configuration','itemisation'),'proposal_scope')
            service.validate_plan(plan['operation'],deepcopy(plan['plan']))
        else: check(bool(blocker),'missing_blocker')
        info,value,risk,cost=factors
        # Ordinal prioritisation: coverage, mechanical leverage and risk, less
        # validation effort. No claim of statistical information gain or savings.
        score=3*info+2*value+2*risk-cost
        h={'id':mm.fingerprint({'model':binding,'key':key}),'key':key,'kind':kind,'question':question,
            'status':'proposal_ready' if plan is not None else 'deferred', 'blocker':blocker,
            'priority':{'information':info,'optimisationPotential':value,'dependencyRisk':risk,'evaluationEffort':cost,'score':score},
            'edgeIds':ids,'nativeEvidencePaths':refs_native,'sourceIds':sources,'dependencyRiskEdgeIds':risks,
            'compensationDirections':list(compensation),'plan':deepcopy(plan),
            'causalStatus':'not_tested','costStatus':'unknown','uptime':'unverified',
            'requiresNativeValidation':True,'recommendationEligible':False}
        hypotheses[key]=h

    # Conditional sensitivity is separate from replacement value. Use exact
    # configuration old/new values from the service, not effective values as old.
    for key,(section,name,cap,domain) in sorted(CONDITIONS.items(), key=lambda x:(x[0]=='conditionEnemyShocked',x[0])):
        if key=='conditionEnemyShocked' and 'condition:conditionShockEffect' in hypotheses:
            continue  # First resolve shock sensitivity; full removal is a later question.
        rule=service.RULES.get(key)
        if rule is None or key not in inputs or 'configuration' not in service.OPERATIONS: continue
        old,new=rule
        if type(inputs[key]) is not type(old) or inputs[key]!=old: continue
        effective=c[section].get(name)
        if not mm.finite(effective) or effective<=0: continue
        if section=='stats' and mm.finite(new) and effective<=new: continue
        if cap and (c['capabilities'].get(cap)!=1 or cap not in c['sourceEvidence']): continue
        ids=[e['id'] for e in edges if e['state'] in ('observed','applied') and
             ((section=='stats' and e['kind']=='condition_stat' and e['target']=='subsystem:condition_stat:'+name) or
              (section=='flags' and name=='player:OnConsecratedGround' and 'condition:player:OnConsecratedGround' in e['sources']) or
              (section=='flags' and 'condition:'+name in e['sources']))]
        paths=['baseline.inputs.'+key,'baseline.conditions.'+section+'.'+name]
        if cap: paths.extend(['baseline.conditions.capabilities.'+cap,'baseline.conditions.sourceEvidence.'+cap])
        # Defensive and offensive gaps both matter; capability-only has higher
        # uncertainty but cannot be labelled effective stack count.
        info=3 if section=='capabilities' or cap else 2
        risk=3 if domain=='defence' else 2
        add('condition:'+key,'conditional_sensitivity','How sensitive is configured performance to reducing '+key+'?',ids,paths,
            (info,1,risk,1),('identify sustainable source or alternate scaling',),
            {'operation':'configuration','plan':{'edits':[{'key':key,'old':old,'new':new}]}})

    # Provisional build-enabling functions take precedence over price speculation.
    for e in edges:
        if not e['preserveFunction']: continue
        add('preserve:'+e['id'],'preserve_function','Can an alternative preserve the observed '+e['kind']+' function?', [e['id']],[],
            (3,3,3,3),('preserve activation mechanism','investigate mana cost, reservation and usable pool together'),
            blocker='arbitrary_equipment_and_resource_compensation_not_supported')

    # Group cross-system relationships instead of scheduling one test per edge.
    relations=defaultdict(list); unattributed=defaultdict(list); scaling=defaultdict(list); conditions=defaultdict(list)
    for e in edges:
        cls=e['mechanicalClass']
        if cls=='unknown':
            add('unknown:'+e['id'],'resolve_conflict','Resolve '+e['state']+' evidence for '+e['kind']+'.',[e['id']],[],(3,1,3,2),blocker='native_evidence_resolution_required')
        elif cls=='unattributed_scaling': unattributed[e['target']].append(e['id'])
        elif cls=='conditional_observation':
            # Native sensitivity and uptime are distinct questions, even for
            # conditions that can be edited. Group rather than test all flags.
            conditions[(e['kind'],e['target'])].append(e['id'])
        elif cls=='relationship_observed': relations[(e['kind'],tuple(sorted(e['sources'])))].append(e['id'])
        elif cls=='scaling_observed':
            for s in e['sources']:
                if kinds[s] in ('equipment','passive','jewel'): scaling[s].append(e['id'])
    for (kind,sources),ids in sorted(relations.items()):
        if not sources: continue
        high=any('cross_item_dependency' in by_id[i]['roles'] or 'cross_system_dependency' in by_id[i]['roles'] for i in ids)
        add('relationship:'+mm.fingerprint([kind,sources]),'dependency_relationship','Can the '+kind+' relationship be preserved when its source changes?',ids,[],
            (3 if high else 2,2,3 if high else 2,3),('preserve linked components and verify combined native state',),blocker='dependency_aware_candidate_discovery_required')
    for (kind,target),ids in sorted(conditions.items()):
        add('uptime:'+mm.fingerprint([kind,target]),'sustainability_question','What establishes sustainable availability of '+kind+'?',ids,[],
            (3,1,2,3),('verify actual generation, source and uptime independently',),blocker='sustained_combat_evidence_required')
    for target,ids in sorted(unattributed.items()):
        add('attribution:'+target,'resolve_attribution','Which native source accounts for this scaling evidence?',ids,[],(3,2,2,2),blocker='native_attribution_required')
    for s,ids in sorted(scaling.items()):
        targets={by_id[i]['target'] for i in ids}
        add('scaling:'+s,'replacement_opportunity','Which observed scaling functions of this '+kinds[s]+' can be preserved more cheaply?',ids,[],
            (2,min(3,len(targets)),3 if any(by_id[i]['preserveFunction'] for i in related[s]) else 2,3),
            ('compare functionally equivalent alternatives','investigate cross-component compensation'),blocker='exact_candidate_and_supported_native_edit_required')
    for gap in sorted(set(g['gaps'])):
        add('gap:'+gap,'resolve_gap','Resolve a missing native evidence section or source.',[],['graph.gaps:'+gap],(3,1,2,2),blocker='native_evidence_resolution_required')

    # A concrete supported equipment sensitivity is available only when the
    # native attributed flat-life evidence matches the service's reference roll.
    # The native service itself still checks raw modifier and socket identity.
    rows=mm.array(a.get('dependencies',{}).get('treeDefence',{}).get('modifiers',[]),512)
    glove_rows=[]
    for i,r in enumerate(rows,1):
        if r.get('source')=='equipment' and r.get('slot')=='Gloves' and r.get('kind')=='Life' and r.get('type')=='BASE' and r.get('value')==129:
            ids=[e['id'] for e in edges if e['kind']=='defence_evidence' and e['state']=='observed' and 'treeDefence.modifiers:'+str(i) in e['evidence'] and any(s.startswith('equipment:Gloves:') for s in e['sources'])]
            if ids: glove_rows.append((i,ids))
    if len(glove_rows)==1 and 'itemisation' in service.OPERATIONS:
        i,ids=glove_rows[0]
        add('gloves:flat_life','modifier_sensitivity','How much defence is lost with a lower glove life roll?',ids,['assessment.dependencies.treeDefence.modifiers:'+str(i)],
            (2,3,2,1),('investigate life or mitigation elsewhere','compare both DPS and EHP before cost decisions'),
            {'operation':'itemisation','plan':{'item':{'kind':'life','value':100}}})

    def ordered(status):
        return sorted((h for h in hypotheses.values() if h['status']==status),key=lambda h:(-h['priority']['score'],h['key']))
    ready=ordered('proposal_ready'); deferred=ordered('deferred')
    # No execution order or quota is implied. The future controller must choose
    # at most one hypothesis and reassess after each validated result.
    return {'version':VERSION,'modelBinding':binding,'knowledgeKey':model['knowledgeKey'],
        'sourceCommit':model['identity']['sourceCommit'],'engineIdentity':model['identity']['engineIdentity'],
        'benchmark':deepcopy(model['benchmark']),'readyCount':len(ready),'deferredCount':len(deferred),
        'ready':ready[:limit],'deferred':deferred[:limit],'readyOmitted':max(0,len(ready)-limit),'deferredOmitted':max(0,len(deferred)-limit),
        'kindCounts':dict(sorted(Counter(h['kind'] for h in hypotheses.values()).items())),
        'selectionPolicy':'ordinal_evidence_priority_no_execution','experimentsExecuted':0,
        'marketAccess':False,'authoritativeTargets':False,'recommendationEligible':False,'uptime':'unverified','knowledgePersistence':'not_written'}


def summary(result):
    def row(h):
        return {'key':h['key'],'kind':h['kind'],'question':h['question'],'priority':h['priority'],
            'evidenceEdges':len(h['edgeIds']),'nativeEvidencePaths':h['nativeEvidencePaths'],
            'dependencyRiskEdges':len(h['dependencyRiskEdgeIds']),'compensationDirections':h['compensationDirections'],
            'plan':h['plan'],'blocker':h['blocker']}
    return {**{k:deepcopy(v) for k,v in result.items() if k not in ('ready','deferred')},
            'ready':[row(h) for h in result['ready']],'deferred':[row(h) for h in result['deferred']]}
