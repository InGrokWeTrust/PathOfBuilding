"""N3.4a: bounded evidence-guided compensation over native supported edits.

Trusted receipt adapters supply measured alternatives, not predicted prices.
Pair different component edits only when one addresses a measured deficit of
another. No additive DPS/EHP prediction, config inflation, or application.
Graph coverage and historical summary legality are explicitly incomplete.
"""
from copy import deepcopy
import time
import ai_mechanical_model as mm
import ai_hypothesis_engine as hyp
import ai_native_service as native
import ai_experiment_controller as controller

VERSION = 1
AXES = ('CombinedDPS', 'TotalEHP')
SINGLES = {'itemisation', 'skill_gems', 'passive_tree'}
MAX_RECORDS = 64
MAX_FRESH = 2
check = controller.check


def plan_key(proposal):
    check(type(proposal) is dict and set(proposal)=={'operation','plan'} and proposal['operation'] in SINGLES|{'combined'}, 'compensation_scope')
    p=proposal['plan']; native.validate_plan(proposal['operation'],deepcopy(p))
    check('edits' not in p,'configuration_not_compensation')
    return mm.fingerprint(proposal)


def index(model, records):
    check(type(records) in (tuple,list) and len(records)<=MAX_RECORDS,'compensation_history_limit')
    context=controller.context_key(model); out={}; stale=0
    for r in records:
        check(type(r) is dict and set(r)=={'context','proposal','metrics','receiptSHA256','sourceCommit','recordId','preservation'},'compensation_record_shape')
        check(mm.hexid(r['context'],64) and mm.hexid(r['receiptSHA256'],64) and mm.hexid(r['sourceCommit'],40) and mm.text(r['recordId']) and r['preservation']==7,'compensation_record_identity')
        key=plan_key(r['proposal'])
        if r['context']!=context: stale+=1;continue
        controller.metric_summary(r['metrics'],model['metrics'])
        if key in out:
            check(out[key]['metrics']==r['metrics'],'compensation_history_conflict');continue
        out[key]=deepcopy(r)
    return out,stale


def affected(model, proposal):
    """Observed reference-side associations; additions and gem effects may be partial."""
    p=proposal['plan']; g=model['graph']; ids={e['id'] for e in g['entities']}; touched=set(); missing=[]
    if 'item' in p:
        matches={x for x in ids if x.startswith('equipment:Gloves:') and x.count(':')==2}
        if not matches:missing.append('glove_source')
        touched.update(matches)
    if 'tree' in p:
        for node in p['tree']['removes']:
            x='node:'+str(node)
            if x in ids:touched.add(x)
            else:missing.append('removed_node:'+str(node))
        # Unallocated nodes are not expected in a reference-only graph.
        if p['tree']['adds']:missing.append('added_nodes_native_validation_required')
    if 'gem' in p:
        matches={x for x in ids if ':effect:' in x and x.rsplit(':',1)[-1]==p['gem']['oldSkillId']}
        if not matches:missing.append('support_effect_mapping_partial')
        touched.update(matches)
    edges=[e for e in g['edges'] if touched.intersection(e['sources']) or e['target'] in touched]
    protected=[e['id'] for e in edges if e['preserveFunction'] or e['mechanicalClass']=='unknown' or e['kind'] in ('ordinary_grant','selected_mastery','node_override','socketed_jewel','cluster_parent','conquest_identity','forbidden_pair','ring_reflection')]
    return {'sources':sorted(touched),'observedEdges':sorted(e['id'] for e in edges),'protectedEdges':sorted(protected),'coverageGaps':sorted(missing),'coverage':'partial'}


def discover(model, records):
    """Only generate combinations with measured directional evidence; not all pairs."""
    history,stale=index(model,records);base=model['metrics'];proposals={};deferred=[]
    singles=[(k,r) for k,r in sorted(history.items()) if r['proposal']['operation'] in SINGLES]
    for ak,a in singles:
        if a['proposal']['operation'] not in ('itemisation','skill_gems'):continue
        deficit=[k for k in AXES if a['metrics'][k]<base[k]]
        if not deficit:continue
        found=False
        for ck,c in singles:
            if ak==ck or set(a['proposal']['plan']) & set(c['proposal']['plan']):continue
            gains=[k for k in deficit if c['metrics'][k]>base[k]]
            if not gains:continue
            p={'operation':'combined','plan':{**deepcopy(a['proposal']['plan']),**deepcopy(c['proposal']['plan'])}}
            key=plan_key(p); impact=affected(model,p)
            if impact['protectedEdges'] or any(v.startswith('removed_node:') for v in impact['coverageGaps']):
                deferred.append({'anchor':a['recordId'],'compensator':c['recordId'],'reason':'protected_or_unmapped_dependency','impact':impact});continue
            found=True
            if key in proposals:continue
            # Ranking only: favour more affected axes and fewer observed adverse axes.
            adverse=[k for k in AXES if c['metrics'][k]<base[k]]
            proposals[key]={'key':key,'proposal':p,'anchor':deepcopy(a),'compensator':deepcopy(c),'deficitAxes':deficit,'directionalGainAxes':gains,'compensatorAdverseAxes':adverse,'impact':impact,'alreadyMeasured':key in history}
        if not found:deferred.append({'anchor':a['recordId'],'deficitAxes':deficit,'reason':'no_supported_measured_compensator'})
    ordered=sorted(proposals.values(),key=lambda p:(-len(p['directionalGainAxes']),len(p['compensatorAdverseAxes']),p['key']))
    queue=hyp.generate(model,native,limit=hyp.MAX_SHORTLIST)
    return {'proposals':ordered,'deferred':deferred,'staleHistoryIgnored':stale,'historyCount':len(history),'highestDeferred':[{k:h[k] for k in ('key','blocker','compensationDirections')} for h in queue['deferred'][:3]],'deferredHypotheses':queue['deferredCount']}


def evaluate(row, model, proposal, anchor):
    baseline=model['nativeEvidence']['baseline'];result=controller.interpret(row,'combined',baseline)
    if result['status']!='measured':return result
    checks=result['checks'];checks['configurationUnchanged']=row['inputs']==baseline['inputs']
    # No configuration edits here; do not accept loss of an observed condition.
    checks['activeConditionFlagsPreserved']=all(row['conditions']['flags'].get(k)==v for k,v in baseline['conditions']['flags'].items() if v==1)
    checks['conditionSourceCountsPreserved']=row['conditions']['sourceEvidence']==baseline['conditions']['sourceEvidence']
    checks['conditionIssuesUnchanged']=row['conditions']['issues']==baseline['conditions']['issues']
    if 'tree' in proposal['plan']:
        points=row.get('points',{});p=proposal['plan']['tree']
        checks['fundedPassiveEdit']=points.get('pointsAdded')==len(p['adds']) and points.get('refundsRequired')==len(p['removes']) and points.get('pointsAfter',1001)<=points.get('pointCeiling',-1)
    compatible=all(checks.values());result['mechanicalCompatibility']='native_checks_passed' if compatible else 'native_checks_failed'
    result['configuredThresholdsMet']=compatible and result['meetsDPS'] and result['meetsEHP']
    result['changeFromAnchor']={k:row['metrics'][k]-anchor['metrics'][k] for k in AXES}
    result['recoveredAxes']=[k for k in AXES if anchor['metrics'][k]<baseline['metrics'][k]<=row['metrics'][k]]
    result['remainingDeficitAxes']=[k for k in AXES if row['metrics'][k]<baseline['metrics'][k]]
    result['dependencyCoverage']='partial_native_checks_not_full_graph_reconciliation'
    result['costStatus']='unknown';return result


def run(session, model, records, *, max_experiments=1, max_seconds=20):
    check(type(max_experiments) is int and 0<=max_experiments<=MAX_FRESH,'compensation_budget')
    check(mm.finite(max_seconds) and 0<max_seconds<=120,'compensation_time')
    deadline=time.monotonic()+max_seconds;session.check_owner();session.verify_context()
    check(session.state=='ready' and session.sequence==0,'fresh_compensation_session')
    actual=session.identity;ident=model['identity'];check(all(ident[k]==actual[k] for k in ('sourceCommit','engineTree','inputSHA256')),'compensation_session_identity')
    check(mm.fingerprint(session.ready['assessment'])==model['assessmentSHA256'] and mm.fingerprint({k:v for k,v in session.ready['baseline'].items() if k!='cpuMs'})==model['baselineEvidenceSHA256'],'compensation_session_evidence')
    snapshot=mm.fingerprint(model);ready_hash=mm.fingerprint(session.ready)
    history,_=index(model,records);discovery=discover(model,records);results=[];attempts=0;stop='no_supported_compensation';reused=0
    for q in discovery['proposals']:
        p=q['proposal'];key=plan_key(p)
        if key in history:
            old=history[key];result=controller.metric_summary(old['metrics'],model['metrics']);result.update(status='historical_measured',mechanicalCompatibility='summary_only_not_revalidated',configuredThresholdsMet=False,recommendationEligible=False,costStatus='unknown',uptime='unverified');source='retained_receipt';reused+=1
        else:
            if attempts>=max_experiments:stop='experiment_budget';break
            session.verify_context();check(session.state=='ready' and session.sequence==attempts,'compensation_sequence')
            check(mm.fingerprint(model)==snapshot and mm.fingerprint(session.ready)==ready_hash,'compensation_baseline_mutation')
            seconds=deadline-time.monotonic()
            if seconds<=0:stop='time_budget';break
            attempts+=1;cid='n34-'+key[:32]
            reply=session.request('combined',deepcopy(p['plan']),candidate_id=cid,timeout=min(30,seconds))
            check(session.sequence==attempts and session.state=='ready' and reply['sequence']==attempts and reply['candidateId']==cid and reply['operation']=='combined' and all(reply[k]==v for k,v in actual.items()) and reply['authoritativeTargets'] is False and reply['recommendationEligible'] is False and reply['marketNetwork']=='disabled','compensation_result_identity')
            result=evaluate(reply['row'],model,p,q['anchor']);source='fresh_native'
        results.append({'proposal':deepcopy(p),'anchorRecord':q['anchor']['recordId'],'compensatorRecord':q['compensator']['recordId'],'impact':q['impact'],'source':source,'result':result})
        if source=='fresh_native' and result['mechanicalCompatibility']!='native_checks_passed':stop='native_compatibility_review';break
        if result['configuredThresholdsMet']:stop='configured_thresholds_met';break
    else:
        if results:stop='supported_combinations_resolved'
    session.verify_context();check(session.sequence==attempts and mm.fingerprint(model)==snapshot and mm.fingerprint(session.ready)==ready_hash,'compensation_preservation')
    return {'version':VERSION,'contextKey':controller.context_key(model),'benchmark':deepcopy(model['benchmark']),'historyCount':discovery['historyCount'],'staleHistoryIgnored':discovery['staleHistoryIgnored'],'proposalsGenerated':len(discovery['proposals']),'deferred':discovery['deferred'],'highestDeferred':discovery['highestDeferred'],'deferredHypotheses':discovery['deferredHypotheses'],'historicalCombinedReused':reused,'experimentsExecuted':attempts,'results':results,'stopReason':stop,'authoritativeTargets':False,'recommendationEligible':False,'marketAccess':False,'knowledgePersistence':'not_written','uptime':'unverified'}
