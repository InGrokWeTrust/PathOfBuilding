"""N3.1: read-only mechanical evidence model; no planner, approvals or market.

Use a validated native ready receipt and the existing Lua reconciler. Observed
relationships are not causal ablation results. This module writes no knowledge
records; its identity is suitable for later exact-context knowledge lookup.
"""
from collections import Counter
from copy import deepcopy
import hashlib
import json
import math
import re

VERSION = 1
MAX_GRAPH = 4096

class ModelError(ValueError):
    pass

def require(ok, code):
    if not ok:
        raise ModelError(code)

def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=True, allow_nan=False).encode('ascii')

def fingerprint(value):
    return hashlib.sha256(canonical(value)).hexdigest()

def hexid(value, n):
    return type(value) is str and re.fullmatch('[0-9a-f]{%d}' % n, value) is not None

def text(v):
    return type(v) is str and 0 < len(v) <= 512 and not any(ord(c)<32 for c in v)

def array(v, cap=MAX_GRAPH):
    # Lua dkjson can represent an empty table as an object.
    if v == {}:
        return []
    require(type(v) is list and len(v) <= cap, 'array')
    return v

def finite(v):
    return type(v) in (int, float) and math.isfinite(v)

def classify(edge):
    state, kind, roles, level = (edge[k] for k in ('state','kind','roles','evidenceLevel'))
    if state in ('unresolved','conflict'):
        return 'unknown'
    if state in ('absent','disabled','not_applicable'):
        return 'inactive_or_not_applicable'
    if (kind == 'mana_exception' and state == 'applied' and edge['sources']
            and 'build_enabling_provisional' in roles
            and level in ('corroborated_native','reconciled_native')):
        return 'build_enabling_provisional'
    if level == 'configured_observation' or kind in ('configured_condition','configured_flask','aura_self_merge','aura_flag','condition_stat'):
        return 'conditional_observation'
    if kind in ('scaling_evidence','scaling_aggregate','defence_evidence','defence_total','damage_shift','strength_total'):
        return 'scaling_observed' if edge['sources'] or level in ('derived_aggregate','native_base') else 'unattributed_scaling'
    if kind in ('reservation','resource_pool','mana_exception'):
        return 'resource_accounting'
    if 'cross_item_dependency' in roles or 'cross_system_dependency' in roles or kind in ('ordinary_grant','ring_reflection','forbidden_pair','socket_quality'):
        return 'relationship_observed'
    return 'inventory_only'

def project_graph(graph):
    require(type(graph) is dict and graph.get('version') == 1 and graph.get('coverage') == 'partial' and graph.get('uptime') == 'unverified', 'graph_identity')
    entities, edges, gaps = (array(graph.get(k), 2048 if k=='gaps' else MAX_GRAPH) for k in ('entities','edges','gaps'))
    require(type(graph.get('sectionsComplete')) is bool and type(graph.get('socketNonGemZero')) is int and graph['socketNonGemZero']>=0, 'graph_metadata')
    ids = set()
    for e in entities:
        require(type(e) is dict and set(e)=={'id','kind'} and text(e['id']) and text(e['kind']) and e['id'] not in ids,'entity')
        ids.add(e['id'])
    seen=set(); projected=[]
    levels={'native_inventory','native_evaluated','native_base','derived_aggregate','native_relationship','configured_observation','reconciled_native','corroborated_native'}
    for e in edges:
        require(type(e) is dict and set(e)==set('id kind sources target state evidenceLevel evidence roles'.split()),'edge_shape')
        require(all(text(e[k]) for k in ('id','kind','target','state','evidenceLevel')) and e['id'] not in seen and e['target'] in ids,'edge_identity')
        require(e['state'] in ('applied','absent','unresolved','disabled','conflict','observed','not_applicable') and e['evidenceLevel'] in levels,'edge_state')
        row=deepcopy(e)
        for key in ('sources','evidence','roles'):
            row[key]=list(array(e[key],256));require(all(text(v) for v in row[key]),'edge_references')
        require(len(set(row['sources']))==len(row['sources']) and set(row['sources'])<=ids and row['evidence'],'edge_sources')
        seen.add(e['id']);role=classify(row)
        row.update(mechanicalClass=role,causalStatus='not_tested',uptime='unverified',preserveFunction=role=='build_enabling_provisional',
                   replacementEligibility='unverified',requiresReview=role in ('unknown','unattributed_scaling','conditional_observation','build_enabling_provisional'))
        projected.append(row)
    require(all(text(g) for g in gaps),'gap')
    sockets=array(graph.get('socketDiagnostics'),4096)
    for s in sockets:
        require(type(s) is dict and set(s)=={'skill','effect','reason'} and all(type(s[k]) is int and s[k]>0 for k in ('skill','effect')) and text(s['reason']),'socket_diagnostic')
    return {'entities':deepcopy(entities),'edges':projected,'gaps':list(gaps),'socketDiagnostics':deepcopy(sockets),'sectionsComplete':graph['sectionsComplete'],'socketNonGemZero':graph['socketNonGemZero']}

def capability_boundaries(service):
    # Derive the operation names and exact config reduction allowlist from the
    # installed service, not a new native calculation or validation engine.
    result={'operations':sorted(service.OPERATIONS), 'configurationReductions':{k:list(v) for k,v in sorted(service.RULES.items())},
            'itemisation':'reference_gloves_life_or_attack_speed_only', 'passive_tree':'ordinary_funded_edits_up_to_two_refunds',
            'skill_gems':'single_existing_support_edit_with_native_identity_validation', 'combined':'explicit_reference_relative_plan',
            'trade':'offline_native_glove_query_only', 'nativePlanValidator':'ai_native_service.validate_plan',
            'requestLimit':service.MAX_JOBS,'sessionSeconds':service.SESSION_SECONDS,'idleSeconds':service.IDLE_SECONDS,
            'arbitraryEquipment':False,'marketAccess':False,'automaticApply':False,'approvalMutation':False}
    if 'equipment' in service.OPERATIONS:
        result['fullItemReplacement']={'slots':sorted(service.EQUIPMENT_SLOTS),'scope':'single_occupied_ordinary_slot_same_socket_layout','candidateAuthenticity':'not_verified','combinedEquipment':False,'dependencyCoverage':'partial_native_capture'}
    if 'equipment_compensation' in service.OPERATIONS:
        result['resourceCompensation']={'scope':'one_full_item_plus_bounded_existing_edits','payment':'native_per_skill_evidence_only','energyShieldPayment':'unsupported_review_required','uptime':'unverified','automaticApply':False}
    return result

def build_model(ready, graph, identity, engine, expected, capabilities):
    """Pure projection; caller must validate native receipt and reconciler first.
    Expected is a caller-supplied benchmark identity, not an approval token.
    """
    require(type(identity) is dict and set(identity)=={'version','context','sourceCommit','engineTree','inputSHA256'} and identity['version']==1,'identity')
    require(hexid(identity['context'],32) and hexid(identity['sourceCommit'],40) and hexid(identity['engineTree'],40) and hexid(identity['inputSHA256'],64) and hexid(engine,64),'fingerprints')
    require(type(ready) is dict and all(ready.get(k)==v for k,v in identity.items()) and ready.get('status')=='ready','receipt_identity')
    require(ready.get('authoritativeTargets') is False and ready.get('recommendationEligible') is False and ready.get('marketNetwork')=='disabled','receipt_authority')
    require(type(expected) is dict and set(expected)=={'inputSHA256','CombinedDPS','TotalEHP'} and expected['inputSHA256']==identity['inputSHA256'],'expected_reference')
    a,b=ready['assessment'],ready['baseline']; m=b['metrics']; am=a['metrics']; ctx=a['context']
    require(a['status']=='probe_ok' and a['mode']=='EFFECTIVE' and b['status']=='measured' and b['preservation']==7 and b['unchanged'] is True and am['AIAssessmentPreservation']==7 and am['AIAssessmentReferenceMet']==1,'native_preservation')
    require(len(m)==8 and all(k in am and finite(v) and finite(am[k]) and math.isclose(v,am[k],rel_tol=1e-8,abs_tol=1e-6) for k,v in m.items()),'baseline_parity')
    require(all(finite(expected[k]) and expected[k]>0 and m[k]==expected[k] for k in ('CombinedDPS','TotalEHP')),'benchmark_parity')
    require(ctx['status']=='captured' and type(ctx['assumptions']) is str and 0<len(ctx['assumptions'])<=65536 and a['dependencies']['status']=='captured','native_context')
    require(all(b['dependencyChecks'].values()) and all(b['evidence'][k]==1 for k in ('AttributeRequirementsMet','AIGemSocketsMet','AIGemMainSkillMet','AIGemItemsMet','AIGemResourceActivationMet','AIGemResourceReservationMet')),'native_compatibility')
    conditions=b['conditions'];require(conditions['uptime']=='unverified','uptime')
    g=project_graph(graph)
    assumptions_sha=hashlib.sha256(ctx['assumptions'].encode('utf-8')).hexdigest()
    # Stable knowledge identity excludes transient process/session IDs and CPU time.
    key={'version':VERSION,'engineIdentity':engine,'engineTree':identity['engineTree'],'sourceCommit':identity['sourceCommit'],'inputSHA256':identity['inputSHA256'],'assumptionsSHA256':assumptions_sha}
    evidence={'assessment':deepcopy(a),'baseline':deepcopy(b)}
    result={'version':VERSION,'identity':key,'knowledgeKey':fingerprint(key),'assessmentSHA256':fingerprint(a),
            'baselineEvidenceSHA256':fingerprint({k:v for k,v in b.items() if k!='cpuMs'}),'graphSHA256':fingerprint(graph),
            'benchmark':deepcopy(expected),'metrics':deepcopy(m),'coverage':'partial','uptime':'unverified','causalExperiments':0,
            'authoritativeTargets':False,'recommendationEligible':False,'marketConfirmed':False,'approvalState':'not_accessed',
            'graph':g,'capabilityBoundaries':deepcopy(capabilities),'nativeEvidence':evidence}
    return result

def summary(model):
    g=model['graph']; rows=g['edges']; b=model['nativeEvidence']['baseline']; a=model['nativeEvidence']['assessment']
    mains=[x for x in b['mechanics']['rows'] if x.get('main')==1]
    require(len(mains)==1,'main_skill')
    main=mains[0]
    return {'version':VERSION,'knowledgeKey':model['knowledgeKey'],'assumptionsSHA256':model['identity']['assumptionsSHA256'],
            'assessmentSHA256':model['assessmentSHA256'],'baselineEvidenceSHA256':model['baselineEvidenceSHA256'],'graphSHA256':model['graphSHA256'],
            'metrics':model['metrics'],'entities':len(g['entities']),'edges':len(rows),'gaps':len(g['gaps']),
            'sectionsComplete':g['sectionsComplete'],'classifications':dict(sorted(Counter(x['mechanicalClass'] for x in rows).items())),
            'edgeStates':dict(sorted(Counter(x['state'] for x in rows).items())), 'socketUnknowns':len(g['socketDiagnostics']),
            'provisionalPreserveFunctions':sum(x['preserveFunction'] for x in rows),'causalExperiments':0,
            'mainResource':{k:main[k] for k in ('ManaCost','ManaCostPayablePool','manaException','sourceSlot','activation')},
            'nativeCapabilities':deepcopy(b['conditions']['capabilities']),'capabilitySourceCounts':deepcopy(b['conditions']['sourceEvidence']),
            'configuredConditions':deepcopy(b['conditions']['stats']),'nativeSkillCount':a['metrics']['AIResourceSkillCount'],
            'coverage':'partial','uptime':'unverified','authoritativeTargets':False,'recommendationEligible':False,
            'marketConfirmed':False,'knowledgePersistence':'not_written'}

# Exact dependency validator/reconciler bridge. No PoB UI is booted here.
# All source bytes are retrieved from the current service's committed tree.
PROJECTION_FILES = (
    'runtime/lua51.dll', 'runtime/lua/dkjson.lua',
    'src/Modules/AIReferenceDependencies.lua', 'src/Modules/AIReferenceDependencyReceipt.lua',
    'src/Modules/AIReferenceScaling.lua', 'src/Modules/AIReferenceTreeDefence.lua',
    'src/Modules/AIReferenceConditions.lua', 'src/Modules/AIReferenceResidual.lua',
    'src/Modules/AIReferenceAttribution.lua', 'src/Modules/AIReferenceReconciliation.lua',
    'src/Modules/AIResourceMechanics.lua',
)
PROJECTION_LUA = r'''
package.path="?.lua;../runtime/lua/?.lua"
package.cpath=""
package.loadlib=nil
os.execute=nil;io.popen=nil
assert(require("bit").band(7,3)==3)
local json=require("dkjson")
local f=assert(io.open("../assessment.json","rb"))
local raw=f:read(524289);f:close();assert(raw and #raw<=524288)
local a,pos,err=json.decode(raw,1,nil);assert(a and not err)
local d=require("Modules.AIReferenceDependencyReceipt")
assert(a.dependencies.status=="captured")
assert(d.validate(a.dependencies,a.metrics,a.context,a.mechanics,a.resources))
local r=require("Modules.AIReferenceReconciliation")
local g=assert(r.build(a.dependencies))
return assert(json.encode(g))
'''

def _project_child():
    """Fixed isolated Lua DLL entry point. Only private temporary input/output."""
    import ctypes
    import os
    from pathlib import Path
    root=Path.cwd().parent
    require(Path.cwd().name=='src' and (root/'assessment.json').is_file(),'projection_directory')
    with os.add_dll_directory(str(root/'runtime')):
        dll=ctypes.CDLL(str(root/'runtime'/'lua51.dll'))
        def bind(name,result,*params):
            fn=getattr(dll,name);fn.restype=result;fn.argtypes=params;return fn
        ptr=ctypes.c_void_p; integer=ctypes.c_int
        new=bind('luaL_newstate',ptr);libs=bind('luaL_openlibs',None,ptr);close=bind('lua_close',None,ptr)
        load=bind('luaL_loadfile',integer,ptr,ctypes.c_char_p);call=bind('lua_pcall',integer,ptr,integer,integer,integer)
        string=bind('lua_tolstring',ptr,ptr,integer,ctypes.POINTER(ctypes.c_size_t))
        state=new();require(bool(state),'projection_state')
        try:
            libs(state)
            if load(state,b'../projection.lua') or call(state,0,1,0):
                length=ctypes.c_size_t();p=string(state,-1,ctypes.byref(length))
                msg=ctypes.string_at(p,min(length.value,2048)) if p else b''
                line=re.search(rb':(\d+):',msg)
                (root/'projection-failure.json').write_bytes(canonical({'line':int(line.group(1)) if line else 0}))
                raise ModelError('lua_projection')
            length=ctypes.c_size_t();p=string(state,-1,ctypes.byref(length))
            require(bool(p) and 0<length.value<=2*1024*1024,'projection_size')
            with (root/'graph.json').open('xb') as f:f.write(ctypes.string_at(p,length.value))
        finally:close(state)

def from_native_session(session, expected):
    """Model for a live single-owner NativeService; no extra candidate requests.

    Uses the existing engine identity function without creating a cache/archive.
    Reconciles the exact handshake assessment in a separate small Lua state.
    No caller-supplied graph or approval receipt can enter this adapter.
    """
    import os
    from pathlib import Path
    import subprocess
    import sys
    import tempfile
    import ai_native_service as service
    from ai_reference_probe import validate_report
    from ai_reference_cache import engine_identity
    session.check_owner();session.verify_context()
    require(session.state=='ready' and session.sequence==0,'fresh_baseline_required')
    engine=engine_identity(session.root,session.commit)
    r=deepcopy(session.ready)
    require(validate_report(r['assessment'])['status']=='probe_ok','assessment_validation')
    require(service.validate_row(r['baseline'],'calcs')['status']=='measured','baseline_validation')
    with tempfile.TemporaryDirectory(prefix='pob-mechanical-projection-') as d:
        root=Path(d);(root/'private').mkdir()
        for path in PROJECTION_FILES:
            raw=service.committed(session.root,session.commit,path)
            dst=root/path;dst.parent.mkdir(parents=True,exist_ok=True);dst.write_bytes(raw)
        (root/'assessment.json').write_bytes(service.encode(r['assessment'],service.MAX_RESULT))
        (root/'projection.lua').write_text(PROJECTION_LUA,encoding='ascii')
        child=subprocess.run([sys.executable,'-I','-B',str(Path(__file__).resolve()),'--project-native'],cwd=root/'src',env=service.safe_env(root),stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=30,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
        if child.returncode:
            f=root/'projection-failure.json'
            line=0
            if f.is_file():line=json.loads(f.read_bytes()).get('line',0)
            raise ModelError('native_projection_line_'+str(line))
        graph=service.decode(service.read_bounded(root/'graph.json',2*1024*1024),limit=2*1024*1024)
    session.verify_context();require(session.state=='ready' and session.sequence==0,'context_changed')
    require(engine_identity(session.root,session.commit)==engine,'engine_changed')
    return build_model(r,graph,session.identity,engine,expected,capability_boundaries(service))

if __name__=='__main__':
    import sys
    if sys.argv[1:]==['--project-native']:
        try:_project_child()
        except Exception:raise SystemExit(1)
    else:raise SystemExit(2)
