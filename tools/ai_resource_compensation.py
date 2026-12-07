"""N3.4c: in-memory, evidence-directed resource compensation diagnostics.
Native PoB remains the sole calculator. No invented costs, market, approval,
knowledge writes, or uptime inference. Options are bounded explicit native plans,
not predicted outcomes. Each experiment is reference-relative.
"""
from copy import deepcopy
import hashlib
import json
import ai_native_service as n
import ai_equipment_replacement as equipment

OP = 'equipment_compensation'
COST_FIELDS = ('ManaCost','ManaCostPayablePool','ManaPerSecondCost','LifeCost',
               'LifeUnreserved','LifePerSecondCost','EnergyShield','ESCost','ESPerSecondCost',
               'ManaPercentCost','ManaPercentPerSecondCost','LifePercentCost',
               'LifePercentPerSecondCost','RageCost','RagePerSecondCost','SoulCost')
CAPABILITY_RULES = {'CanHaveSoulEater':'multiplierSoulEater', 'CanGainRage':'multiplierRage',
                    'CanWither':'multiplierWitheredStackCount'}

def digest(v):
    return hashlib.sha256(json.dumps(v,sort_keys=True,separators=(',',':'),allow_nan=False).encode('ascii')).hexdigest()

def resource_summary(row):
    n.require(row['status']=='measured','resource_measurement')
    r=[]
    for x in row['mechanics']['rows']:
        n.require(type(x.get('activation')) is int and x['activation'] in (-1,0,1),'activation_state')
        costs={k:x[k] for k in COST_FIELDS if k in x}
        n.require(all(n.finite(v) and v>=0 for v in costs.values()),'resource_values')
        mana=costs.get('ManaCost');pool=costs.get('ManaCostPayablePool')
        life=costs.get('LifeCost');lp=costs.get('LifeUnreserved')
        # The verified native exception can permit payment despite a nominal deficit.
        gap=max(0,mana-pool) if mana is not None and pool is not None else None
        life_gap=max(0,life-lp) if life is not None and lp is not None else None
        r.append({'skill':x.get('skill','unknown'),'main':x['main'],'activation':x['activation'],
                  'manaReason':x.get('manaReason'),'manaException':x.get('manaException'),
                  'sourceSlot':x.get('sourceSlot'),'unsupported':x.get('unsupported'),
                  'triggered':x.get('triggered'),'costs':costs,'nominalManaGap':gap,
                  'lifeGap':life_gap,'esPaymentStatus':'not_certified',
                  'missingCostFields':[k for k in COST_FIELDS if k not in costs]})
    n.require(sum(x['main']==1 for x in r)==1,'main_resource_identity')
    return {'skills':r,'activation':row['evidence']['AIGemResourceActivationMet'],
            'reservation':row['evidence']['AIGemResourceReservationMet'],
            'manaTotal':row['metrics']['Mana'],'manaFree':row['metrics']['ManaUnreserved'],
            'lifeTotal':row['metrics']['Life'],'lifeFree':row['metrics']['LifeUnreserved'],
            'manaReserved':row['metrics']['Mana']-row['metrics']['ManaUnreserved'],
            'lifeReserved':row['metrics']['Life']-row['metrics']['LifeUnreserved'],
            'allSkillsActivationEstablished':all(x['activation']==1 for x in r),
            'uptime':'unverified','sustainability':'not_established'}

def deficits(ready,row):
    s=resource_summary(row);out=set()
    for x in s['skills']:
        if x['unsupported']==1:out.add('unsupported_payment')
        if x['activation']!=1:
            if x['nominalManaGap'] and x['manaException']!=1:out.add('mana_activation')
            if x['lifeGap'] is not None and x['costs'].get('LifeCost',0)>0 and x['costs']['LifeCost']>=x['costs'].get('LifeUnreserved',0):out.add('life_activation')
            if x['activation']==-1 or x['unsupported']==1:out.add('unsupported_payment')
            out.add('activation')
    if s['reservation']!=1:out.add('reservation')
    before=ready['baseline']['conditions']['capabilities'];after=row['conditions']['capabilities']
    for key in before:
        if before[key]==1 and after.get(key)!=1:out.add('capability:'+key)
    return sorted(out)

def condition_reductions(ready,row):
    """Explicit conservative sensitivity edits for lost native capabilities.
    Never add a buff or claim that a reduction restores a lost capability."""
    b=ready['baseline'];out=[]
    for cap,key in sorted(CAPABILITY_RULES.items()):
        old,new=n.RULES[key]
        if b['conditions']['capabilities'].get(cap)==1 and row['conditions']['capabilities'].get(cap)==0 and type(b['inputs'].get(key)) is type(old) and b['inputs'][key]==old and row['inputs'].get(key)==old:
            out.append({'key':key,'old':old,'new':new})
    return out

def proposals(ready,plan,row,options):
    """Options are source-backed proposed edits. No queue generated for absent
    deficits. Their claimed purpose is a hypothesis, not proof of mechanics."""
    n.validate_plan('equipment',plan);n.validate_row(row,'equipment')
    n.require(row['status']=='measured','resource_measurement')
    equipment.describe(ready,plan,row)
    n.require(type(options) is list and len(options)<=32,'options_bound')
    ds=deficits(ready,row);result=[];seen=set()
    for option in options:
        n.require(n.exact(option,('edit','addresses','evidence')),'option_fields')
        edit=option['edit'];addresses=option['addresses'];ev=option['evidence']
        n.require(type(edit) is dict and len(edit)==1 and set(edit)<= {'gem','tree','edits'},'option_edit')
        n.require(type(addresses) is list and 1<=len(addresses)<=8 and all(type(k) is str and len(k)<=64 for k in addresses),'option_purpose')
        n.require(type(ev) is str and 0<len(ev)<=160 and ev.isascii() and all(c.isprintable() for c in ev),'option_evidence')
        p={**deepcopy(plan),**deepcopy(edit)};n.validate_plan(OP,p)
        covered=sorted(set(ds)&set(addresses))
        if not covered:continue
        # Explicitly lower unsupported configured buffs in the candidate only.
        # Reductions are never called mechanical recovery.
        reductions=condition_reductions(ready,row)
        if reductions and 'edits' not in p:p['edits']=reductions
        n.validate_plan(OP,p)
        key=digest(p)
        if key in seen:continue
        seen.add(key);result.append({'id':key,'plan':p,'addresses':covered,'sourceEvidence':ev,'status':'hypothesis_only','costStatus':'unknown'})
    return sorted(result,key=lambda x:(-len(x['addresses']),x['id']))

def describe(ready,plan,control,row):
    n.validate_plan(OP,plan);n.validate_row(row,OP)
    single={'replacement':plan['replacement']};n.validate_row(control,'equipment')
    old=equipment.describe(ready,single,control);n.require(old['status']=='measured','control_required')
    result=equipment.describe(ready,single,row)
    result.update(controlDeficits=deficits(ready,control),fullEquivalenceEstablished=False,
                  recommendationEligible=False,authoritativeTargets=False,configuredThresholdsMet=False)
    if row['status']!='measured':return result
    s=resource_summary(row);old_s=resource_summary(control);remaining=deficits(ready,row)
    result.update(resourceBefore=old_s,resourceAfter=s,remainingResourceDeficits=remaining,
                  recoveredResourceDeficits=sorted(set(result['controlDeficits'])-set(remaining)),
                  activationRestored=old_s['activation']!=1 and s['activation']==1 and s['allSkillsActivationEstablished'],
                  configuredAxesMet=result['meetsDPS'] and result['meetsEHP'],
                  originalMechanicIdentityPreserved=all(result['checks'].values()),
                  resourceScope='bounded_native_payment_and_reservation',
                  remainingReview='full_dependency_reconciliation_and_uptime_required')
    # Mechanism substitution is not identity preservation. Never promote it
    # to equivalence; even native activation alone says nothing about uptime.
    return result

class CompensationSession:
    def __init__(self,session,expected):
        self.session=session;self.reference=equipment.ReplacementSession(session,expected);self.seen=set();self.issued={};self.control=None;self.plan=None;self.sequence=session.sequence
    def measure(self,slot,raw,timeout=30):
        n.require(self.control is None,'one_control_per_session')
        n.require(self.session.sequence==self.sequence,'sequence_drift')
        p=equipment.plan(slot,raw);self.session.check_owner();self.session.verify_context()
        row=self.session.request('equipment',p,candidate_id='resource-control',timeout=timeout)['row']
        result=equipment.describe(self.session.ready,p,row)
        self.sequence+=1;n.require(self.session.sequence==self.sequence,'sequence_drift')
        self.plan=p;self.control=deepcopy(row);return result
    def propose(self,options):
        n.require(self.control is not None,'control_required')
        n.require(self.session.sequence==self.sequence,'sequence_drift')
        result=proposals(self.session.ready,self.plan,self.control,options)
        self.issued={x['id']:deepcopy(x) for x in result}
        return result
    def evaluate(self,option,timeout=30):
        n.require(self.control is not None,'control_required')
        n.require(self.session.sequence==self.sequence,'sequence_drift')
        n.require(type(option) is dict and option.get('id') in self.issued and option==self.issued[option['id']],'proposal_not_issued')
        p=deepcopy(option['plan']);n.validate_plan(OP,p)
        n.require(p['replacement']==self.plan['replacement'] and digest(p)==option['id'],'proposal_identity')
        n.require(option['id'] not in self.seen and len(self.seen)<3,'compensation_budget')
        self.seen.add(option['id']);self.session.check_owner();self.session.verify_context()
        r=self.session.request(OP,p,candidate_id='resource-'+str(len(self.seen)),timeout=timeout)['row']
        self.sequence+=1;n.require(self.session.sequence==self.sequence,'sequence_drift')
        return describe(self.session.ready,p,self.control,r)
