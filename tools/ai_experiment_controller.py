"""N3.3: bounded, single-owner, reference-relative native investigations.

Historical records must come from a trusted, independently verified receipt
adapter. Context fingerprints are compatibility checks, not authentication.
No persistence, market, approval, application or autonomous candidate creation.
"""
from copy import deepcopy
import time
import ai_mechanical_model as mm
import ai_hypothesis_engine as hypotheses
import ai_native_service as native

VERSION = 1
MAX_EXPERIMENTS = 8
REQUIRED = ('AttributeRequirementsMet', 'AIGemSocketsMet', 'AIGemMainSkillMet',
            'AIGemItemsMet', 'AIGemResourceActivationMet', 'AIGemResourceReservationMet')


def check(ok, reason):
    if not ok:
        raise mm.ModelError(reason)


def context_key(model):
    """Exclude only source-commit/tree IDs; the verified engine hashes native code.

    Retain exact baseline, assumptions, assessment and reconciled graph bindings.
    A new engine or change of any mechanical evidence invalidates reuse.
    """
    hypotheses.validate_model(model, native)
    ident = model['identity']
    return mm.fingerprint({k: ident[k] for k in ('engineIdentity','inputSHA256','assumptionsSHA256')} |
                          {k: model[k] for k in ('assessmentSHA256','baselineEvidenceSHA256','graphSHA256')} |
                          {'benchmark':model['benchmark'], 'projection':mm.fingerprint(model['graph']),
                           'capabilities':model['capabilityBoundaries']})


def plan_key(proposal):
    check(type(proposal) is dict and set(proposal)=={'operation','plan'} and
          proposal['operation'] in ('itemisation','configuration'),'experiment_scope')
    native.validate_plan(proposal['operation'],deepcopy(proposal['plan']))
    return mm.fingerprint(proposal)


def metric_summary(metrics, baseline):
    check(type(metrics) is dict and set(metrics)==native.METRICS and
          all(mm.finite(v) and v>=0 for v in metrics.values()) and
          all(metrics[k]>0 and baseline[k]>0 for k in ('CombinedDPS','TotalEHP')), 'experiment_metrics')
    ratios={k:metrics[k]/baseline[k] for k in ('CombinedDPS','TotalEHP')}
    check(all(mm.finite(v) for v in ratios.values()),'ratio_overflow')
    return {'metrics':deepcopy(metrics),'ratios':ratios,
            'meetsDPS':metrics['CombinedDPS']>=baseline['CombinedDPS'],
            'meetsEHP':metrics['TotalEHP']>=baseline['TotalEHP']}


def interpret(row, op, baseline):
    native.validate_row(row,op)
    check(row['preservation']==7 and row['unchanged'] is True,'experiment_preservation')
    if row['status']!='measured':
        return {'status':row['status'],'reason':row['reason'],'mechanicalCompatibility':'not_established',
                'configuredThresholdsMet':False,'recommendationEligible':False}
    result=metric_summary(row['metrics'],baseline['metrics'])
    ev=row['evidence']; checks={k:ev.get(k)==1 for k in REQUIRED}
    checks.update(row['dependencyChecks'])
    checks['skillCountPreserved']=ev['AIResourceSkillCount']==baseline['evidence']['AIResourceSkillCount']
    main=next(x for x in row['mechanics']['rows'] if x['main']==1)
    checks['mainActivation']=main.get('activation')==1
    compatible=all(checks.values())
    changes={}
    for key in ('flags','stats','capabilities','sourceEvidence'):
        a=baseline['conditions'][key];b=row['conditions'][key]
        changes[key]={k:{'before':deepcopy(a.get(k)), 'after':deepcopy(b.get(k))}
                      for k in sorted(a.keys()|b.keys()) if a.get(k)!=b.get(k)}
    return {**result,'status':'measured','checks':checks,'conditionChanges':changes,
            'conditionIssues':deepcopy(row['conditions']['issues']),
            'mainResource':{k:main.get(k) for k in ('ManaCost','ManaCostPayablePool','manaException','sourceSlot','activation')},
            'mechanicalCompatibility':'native_checks_passed' if compatible else 'native_checks_failed',
            'configuredThresholdsMet':compatible and result['meetsDPS'] and result['meetsEHP'],
            'uptime':'unverified','recommendationEligible':False}


def history_index(model, records):
    """Only diagnostic sensitivity reuse; no full legality from summary receipts."""
    check(type(records) in (list,tuple) and len(records)<=128,'history_limit')
    context=context_key(model); out={}; stale=0
    for rec in records:
        check(type(rec) is dict and set(rec)=={'context','proposal','metrics','receiptSHA256','sourceCommit','recordId','preservation'},'history_shape')
        check(mm.hexid(rec['context'],64) and mm.hexid(rec['receiptSHA256'],64) and mm.hexid(rec['sourceCommit'],40) and mm.text(rec['recordId']) and rec['preservation']==7,'history_identity')
        key=plan_key(rec['proposal'])
        if rec['context']!=context:
            stale+=1; continue
        metrics=metric_summary(rec['metrics'],model['metrics'])
        if key in out:
            check(out[key]['metrics']==rec['metrics'],'history_conflict')
            continue
        out[key]={**metrics,'status':'historical_measured','mechanicalCompatibility':'summary_only_not_revalidated',
                  'configuredThresholdsMet':False,'uptime':'unverified','recommendationEligible':False,
                  'receiptSHA256':rec['receiptSHA256'],'sourceCommit':rec['sourceCommit'],'recordId':rec['recordId']}
    return out,stale


def domain(h):
    if h['kind']=='modifier_sensitivity':return 'defence'
    key=h['plan']['plan']['edits'][0]['key']
    return hypotheses.CONDITIONS[key][3]


def rank(h, observed):
    # Diversity and related-evidence redundancy, not inferred price or damage.
    # A material measured loss increases the value of investigating a distinct
    # domain instead of repeatedly stressing the same mechanical pathway.
    score=h['priority']['score']; bonus=0; penalty=0
    refs=set(h['dependencyRiskEdgeIds'])|set(h['edgeIds'])
    for prev,r in observed:
        if r['status'] not in ('measured','historical_measured'):continue
        loss=any(v<.95 for v in r['ratios'].values())
        if loss and domain(h)!=domain(prev):bonus=max(bonus,2)
        other=set(prev['dependencyRiskEdgeIds'])|set(prev['edgeIds'])
        if refs and other and refs & other:penalty=max(penalty,2)
    return score+bonus-penalty,bonus,penalty


def run(session, model, *, history=(), max_experiments=2, max_seconds=20, min_priority=10):
    """Generate current proposals, reuse exact-context records, dispatch one at a time.

    Caller owns and closes a fresh NativeService. Budget includes controller time
    and bounds each request timeout; native transport cleanup may overrun it.
    A service failure propagates (no retry); rejected/incompatible rows stop.
    """
    check(type(max_experiments) is int and 0<=max_experiments<=MAX_EXPERIMENTS,'experiment_budget')
    check(mm.finite(max_seconds) and 0<max_seconds<=120,'time_budget')
    check(type(min_priority) is int and 0<=min_priority<=32,'priority_floor')
    start=time.monotonic();deadline=start+max_seconds
    session.check_owner();session.verify_context()
    check(session.state=='ready' and session.sequence==0,'fresh_session_required')
    ident=model['identity']; actual=session.identity
    check(all(ident[k]==actual[k] for k in ('sourceCommit','engineTree','inputSHA256')),'session_identity')
    baseline=model['nativeEvidence']['baseline']
    check(mm.fingerprint(session.ready['assessment'])==model['assessmentSHA256'] and
          mm.fingerprint({k:v for k,v in session.ready['baseline'].items() if k!='cpuMs'})==model['baselineEvidenceSHA256'],'session_evidence')
    snapshot=mm.fingerprint(model); ready_hash=mm.fingerprint(session.ready)
    queue=hypotheses.generate(model,native,limit=hypotheses.MAX_SHORTLIST)
    check(queue['readyOmitted']==0,'ready_shortlist_truncated')
    prior,stale=history_index(model,history)
    remaining=[]; observed=[]; results=[]; seen=set(); attempts=0
    def record(h,result,source,score):
        observed.append((h,result));results.append({'key':h['key'],'hypothesisId':h['id'],'plan':deepcopy(h['plan']),
            'source':source,'selectionScore':score,'result':result,'compensationDirections':deepcopy(h['compensationDirections'])})
    for h in queue['ready']:
        key=plan_key(h['plan'])
        if key in seen:continue
        seen.add(key)
        if key in prior:record(h,deepcopy(prior[key]),'retained_receipt',None)
        else:remaining.append(h)
    while remaining:
        if attempts>=max_experiments:stop='experiment_budget';break
        if time.monotonic()>=deadline:stop='time_budget';break
        if session.sequence>=native.MAX_JOBS-1:stop='native_request_budget';break
        ranked=sorted(remaining,key=lambda h:(-rank(h,observed)[0],h['key']))
        h=ranked[0]; score,bonus,penalty=rank(h,observed)
        if score<min_priority:stop='insufficient_priority';break
        remaining.remove(h); p=h['plan'];plan_key(p)
        session.check_owner();session.verify_context()
        check(session.state=='ready' and session.sequence==attempts,'session_sequence')
        check(mm.fingerprint(model)==snapshot and mm.fingerprint(session.ready)==ready_hash,'baseline_mutation')
        seconds=deadline-time.monotonic()
        if seconds<=0:remaining.append(h);stop='time_budget';break
        attempts+=1
        candidate_id='n33-'+h['id'][:32]
        reply=session.request(p['operation'],deepcopy(p['plan']),candidate_id=candidate_id,timeout=min(30,seconds))
        check(session.sequence==attempts and session.state=='ready' and reply['sequence']==attempts and
              reply['candidateId']==candidate_id and reply['operation']==p['operation'] and
              all(reply[k]==v for k,v in actual.items()) and reply['authoritativeTargets'] is False and
              reply['recommendationEligible'] is False and reply['marketNetwork']=='disabled','result_identity')
        result=interpret(reply['row'],p['operation'],baseline)
        record(h,result,'fresh_native',{'score':score,'noveltyBonus':bonus,'overlapPenalty':penalty})
        if result['status']!='measured' or result['mechanicalCompatibility']!='native_checks_passed':
            stop='native_compatibility_review';break
    else:stop='supported_hypotheses_resolved' if queue['readyCount'] else 'no_supported_hypotheses'
    session.verify_context()
    check(mm.fingerprint(model)==snapshot and mm.fingerprint(session.ready)==ready_hash and session.sequence==attempts,'controller_preservation')
    return {'version':VERSION,'contextKey':context_key(model),'modelBinding':queue['modelBinding'],'benchmark':deepcopy(model['benchmark']),
            'readyCount':queue['readyCount'],'deferredCount':queue['deferredCount'],'deferredOmitted':queue['deferredOmitted'],
            'highestDeferred':[{'key':h['key'],'blocker':h['blocker'],'priority':h['priority']['score']} for h in queue['deferred'][:3]],
            'historicalReused':sum(r['source']=='retained_receipt' for r in results),'staleHistoryIgnored':stale,
            'experimentsExecuted':attempts,'remainingSupported':len(remaining),'stopReason':stop,'results':results,
            'authoritativeTargets':False,'recommendationEligible':False,'marketAccess':False,'uptime':'unverified','knowledgePersistence':'not_written'}
