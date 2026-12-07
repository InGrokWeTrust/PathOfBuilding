"""N3.4b single-slot full-item diagnostic adapter; no market or approval.
The native service is the sole calculator and item parser. The bounded
source delta is observed evidence, never a proof of every dependency or
of game-item authenticity. Call on a validated, isolated NativeService.
"""
from collections import Counter
from copy import deepcopy
import hashlib
import json
import ai_native_service as service

VERSION=1


def plan(slot, raw):
    service.require(type(raw) is str, 'replacement_text')
    # Do not silently correct a candidate's contents or socket layout.
    try: digest=hashlib.sha256(raw.encode('ascii')).hexdigest()
    except UnicodeEncodeError: raise service.ServiceError('replacement_text') from None
    result={'replacement':{'slot':slot,'raw':raw,'itemSHA256':digest}}
    service.validate_plan('equipment',result)
    return result


def rows(v):
    service.require(v=={} or type(v) is list,'native_rows')
    return [] if v=={} else v


def delta(before,after,keys):
    # Multisets retain duplicate observed rows; IDs are process-local and the
    # intentional replacement has a different native ID. Do not sum deltas.
    def key(x):return tuple(x[k] for k in keys)
    a,b=Counter(map(key,before)),Counter(map(key,after))
    def expand(c):return [dict(zip(keys,k)) for k in sorted(c) for _ in range(c[k])]
    return {'lost':expand(a-b),'gained':expand(b-a)}


def describe(ready, submitted, row):
    """Interpret the exact accepted native row, not caller-estimated values."""
    service.validate_plan('equipment',submitted)
    service.validate_row(row,'equipment')
    q=submitted['replacement'];slot=q['slot']
    out={'version':VERSION,'slot':slot,'itemSHA256':q['itemSHA256'],
         'status':row['status'],'preservation':row['preservation'],
         'authoritativeTargets':False,'recommendationEligible':False,'marketAccess':False,
         'knowledgePersistence':'not_written','uptime':'unverified','fullEquivalenceEstablished':False,
         'itemAuthenticity':'not_verified','dependencyCoverage':'partial_native_capture'}
    service.require(ready.get('status')=='ready' and ready.get('authoritativeTargets') is False and ready.get('recommendationEligible') is False and ready.get('marketNetwork')=='disabled','reference_authority')
    b=service.validate_row(ready['baseline'],'calcs');d=ready['assessment']['dependencies']
    service.require(b['status']=='measured' and b['preservation']==7 and b['unchanged'] is True and d['status']=='captured','reference_evidence')
    if row['status']!='measured':
        out.update(reason=row['reason'],configuredThresholdsMet=False,mechanicalCompatibility='not_established');return out
    e=row['equipmentEvidence'];service.require(e['slot']==slot and e['itemSHA256']==q['itemSHA256'],'replacement_result_identity')
    a=d['expansion'];t=d['treeDefence'];service.require(a['status']=='partial' and t['status']=='partial','reference_attribution')
    oldslots=[x for x in rows(d['graph']['items']) if x['slot']==slot]
    service.require(len(oldslots)==1 and oldslots[0]['itemId']>0 and oldslots[0]['itemId']!=e['nativeItemId'],'replacement_identity')
    oldid=oldslots[0]['itemId']
    ss=[x for x in rows(a['rows']) if x['slot']==slot and x['itemId']==oldid]
    td=[x for x in rows(t['modifiers']) if x['source']=='equipment' and x['slot']==slot and x['id']==oldid]
    scaling=delta(ss,rows(e['scalingRows']),('kind','scope','value','divisor'))
    defence=delta(td,rows(e['defenceRows']),('kind','type','value'))
    rings=delta(rows(a['links']),rows(e['ringLinks']),('kind','slot','partnerSlot','copyCount'))
    c0,c1=b['conditions'],row['conditions']
    native_fields=('AttributeRequirementsMet','AIGemRequirementsMet','AIGemAttributesMet','AIGemSocketsMet','AIGemMainSkillMet','AIGemItemsMet','AIGemSupportsMet','AIGemActiveSkillsMet','AIGemTriggersMet','AIGemResourceActivationMet','AIGemResourceReservationMet')
    checks={k:row['evidence'].get(k)==1 for k in native_fields}
    checks.update(row['dependencyChecks'])
    checks.update(configurationUnchanged=row['inputs']==b['inputs'],skillCountPreserved=row['evidence']['AIResourceSkillCount']==b['evidence']['AIResourceSkillCount'],
                  activeConditionFlagsPreserved=c1['flags']==c0['flags'],conditionSourceCountsPreserved=c1['sourceEvidence']==c0['sourceEvidence'],conditionIssuesUnchanged=c1['issues']==c0['issues'],
                  ringRelationshipPreserved=not rings['lost'] and not rings['gained'],noUnparsedModifiers=e['unparsedModifiers']==0,
                  attributionSectionsAvailable=not rows(a['issues']) and not rows(t['issues']) and not rows(e['scalingIssues']))
    mainkeys=('ManaCost','ManaCostPayablePool','manaException','sourceSlot','activation')
    def main(r):
        x=[x for x in r['mechanics']['rows'] if x.get('main')==1];service.require(len(x)==1,'main_resource')
        return {k:x[0][k] for k in mainkeys}
    m0,m1=main(b),main(row);checks['mainActivation']=m1['activation']==1
    def changes(x,y):
        return {k:{'before':x.get(k),'after':y.get(k)} for k in sorted(x.keys()|y.keys()) if x.get(k)!=y.get(k)}
    m=row['metrics'];base=b['metrics'];ratios={k:m[k]/base[k] for k in ('CombinedDPS','TotalEHP')}
    meets={k:m[k]>=base[k] for k in ratios};compatible=all(checks.values())
    out.update(metrics=deepcopy(m),ratios=ratios,meetsDPS=meets['CombinedDPS'],meetsEHP=meets['TotalEHP'],checks=checks,
               mechanicalCompatibility='bounded_native_checks_passed' if compatible else 'review_required',configuredThresholdsMet=compatible and all(meets.values()),
               observedScalingDelta=scaling,observedDefenceDelta=defence,observedRingRelationshipDelta=rings,strength={'before':a['strength'],'after':e['strength']},
               mainResource={'before':m0,'after':m1},conditionChanges={k:changes(c0[k],c1[k]) for k in ('flags','stats','capabilities','sourceEvidence')},
               scalingIssues=deepcopy(e['scalingIssues']),unparsedModifiers=e['unparsedModifiers'],
               compensationRequired=[k for k,v in meets.items() if not v],
               activationReviewRequired=not checks['activation'] or not checks['mainManaException'] or not checks['mainActivation'])
    return out


class ReplacementSession:
    """Reference-relative, one request at a time. No retries or duplicate edits."""
    def __init__(self,session,expected):
        session.check_owner();session.verify_context()
        service.require(session.state=='ready' and session.identity['inputSHA256']==expected['inputSHA256'],'reference_identity')
        service.require(all(session.ready['baseline']['metrics'][k]==expected[k] for k in ('CombinedDPS','TotalEHP')),'reference_benchmark')
        self.session=session;self.expected=deepcopy(expected);self.seen=set()
    def evaluate(self,slot,raw,timeout=30):
        p=plan(slot,raw);key=(slot,p['replacement']['itemSHA256'])
        service.require(key not in self.seen,'duplicate_replacement');self.seen.add(key)
        self.session.check_owner();self.session.verify_context()
        response=self.session.request('equipment',p,candidate_id='equip-'+str(len(self.seen)),timeout=timeout)
        return describe(self.session.ready,p,response['row'])
