"""Bounded isolated native PoB calculation service, V1.

Single owner, one outstanding request, no cache/approval/market access. Native
results are diagnostics, not recommendations or authoritative targets. Trusted
committed PoB code only; the isolation is not an OS security sandbox.
"""
import errno
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from xml.etree import ElementTree as ET

import ai_reference_probe as probe

MAX_REQUEST = 65536
MAX_RESULT = 524288
MAX_JOBS = 128
SESSION_SECONDS = 900
IDLE_SECONDS = 120
OPERATIONS = {'calcs': set(), 'reset': set(), 'close': set(),
              'itemisation': {'item'}, 'equipment': {'replacement'},
              'equipment_compensation': {'replacement', 'tree', 'gem', 'edits'}, 'passive_tree': {'tree'},
              'skill_gems': {'gem'}, 'configuration': {'edits'},
              'combined': {'item', 'tree', 'gem', 'edits'},
              'trade': {'item', 'tree', 'gem', 'edits'}}
RULES = {'multiplierRage': (111, 20), 'multiplierSoulEater': (45, 0),
         'multiplierWitheredStackCount': (15, 0), 'conditionShockEffect': (50, 20),
         'buffFortification': (True, False), 'usePowerCharges': (True, False),
         'useFrenzyCharges': (True, False), 'useEnduranceCharges': (True, False),
         'conditionOnConsecratedGround': (True, False), 'conditionEnemyShocked': (True, False)}
METRICS = set('CombinedDPS TotalEHP Life LifeUnreserved Mana ManaUnreserved PhysicalMaximumHitTaken ChaosMaximumHitTaken'.split())
STABLE = set('AttributeRequirementsMet AIGemSocketsMet AIGemMainSkillMet AIGemItemsMet AIGemResourceActivationMet AIGemResourceReservationMet AIResourceSkillCount AIResourceCalculatedCount'.split())

class ServiceError(Exception):
    pass

def require(ok, code='schema'):
    if not ok:
        raise ServiceError(code)

def sha(b): return hashlib.sha256(b).hexdigest()
def blob(b): return hashlib.sha1(b'blob '+str(len(b)).encode()+b'\0'+b).hexdigest()
def exact(v, keys): return type(v) is dict and set(v)==set(keys)
def integer(v,lo,hi): return type(v) is int and lo<=v<=hi
def finite(v): return type(v) in (float,int) and math.isfinite(v)
def token(v): return type(v) is str and re.fullmatch(r'[A-Za-z0-9_-]{1,64}',v) is not None
def hexid(v,n): return type(v) is str and re.fullmatch(r'[0-9a-f]{%d}'%n,v) is not None

def unique(pairs):
    out={}
    for k,v in pairs:
        require(k not in out,'duplicate_key');out[k]=v
    return out

def bad_constant(_): raise ServiceError('nonfinite')

def bounded(value,depth=0,budget=None):
    if budget is None: budget=[0]
    budget[0]+=1;require(depth<=24 and budget[0]<=100000,'json_limit')
    if type(value) is dict:
        for k,v in value.items():
            require(type(k) is str and len(k)<=256,'json_key');bounded(v,depth+1,budget)
    elif type(value) is list:
        for v in value: bounded(v,depth+1,budget)
    elif type(value) is str: require(len(value)<=65536,'json_string')
    elif value is None or type(value) is bool: pass
    else: require(finite(value),'json_number')
    return value

def decode(raw,limit=MAX_RESULT):
    require(type(raw) is bytes and 0<len(raw)<=limit,'json_size')
    try: return bounded(json.loads(raw.decode('utf-8'),object_pairs_hook=unique,parse_constant=bad_constant))
    except (UnicodeError,ValueError,RecursionError,OverflowError) as e: raise ServiceError('json_invalid') from None

def encode(v,limit=MAX_REQUEST):
    bounded(v)
    raw=json.dumps(v,ensure_ascii=True,sort_keys=True,separators=(',',':'),allow_nan=False).encode('ascii')
    require(len(raw)<=limit,'json_size');return raw

EQUIPMENT_SLOTS = frozenset(('Weapon 1','Weapon 2','Helmet','Body Armour','Gloves','Boots','Amulet','Ring 1','Ring 2','Belt'))

def validate_replacement(r):
    require(exact(r,('slot','raw','itemSHA256')) and type(r['slot']) is str and r['slot'] in EQUIPMENT_SLOTS,'replacement_fields')
    raw=r['raw'];require(type(raw) is str and 16<=len(raw)<=8192 and re.fullmatch(r'[\x20-\x7e\n]+',raw) is not None,'replacement_text')
    require(re.match(r'Rarity: (NORMAL|MAGIC|RARE|UNIQUE)\n[^\n]+\n',raw) is not None and len(raw.splitlines())<=128 and raw.count('\n')<=127,'replacement_header')
    require('Custom Modifiers' not in raw and '{custom' not in raw.lower() and '{variant:' not in raw and '{range:' not in raw,'replacement_unresolved')
    require(hexid(r['itemSHA256'],64) and sha(raw.encode('ascii'))==r['itemSHA256'],'replacement_digest')
    return r

def validate_equipment_evidence(e):
    require(exact(e,('slot','itemSHA256','nativeItemId','strength','scalingRows','defenceRows','ringLinks','scalingIssues','unparsedModifiers','coverage')),'equipment_evidence')
    require(type(e['slot']) is str and e['slot'] in EQUIPMENT_SLOTS and hexid(e['itemSHA256'],64) and integer(e['nativeItemId'],1,1000000),'equipment_identity')
    require(finite(e['strength']) and e['strength']>=0 and integer(e['unparsedModifiers'],0,512) and e['coverage']=='partial_native_capture','equipment_capture')
    def rows(k,limit):
        v=e[k];require(v=={} or (type(v) is list and len(v)<=limit),'equipment_rows');return [] if v=={} else v
    def name(v):return type(v) is str and re.fullmatch(r'[A-Za-z0-9_]+',v) is not None and len(v)<=128
    for r in rows('scalingRows',256):
        require(exact(r,('kind','scope','value','divisor','slot','itemId')) and name(r['kind']) and name(r['scope']) and finite(r['value']) and finite(r['divisor']) and r['slot']==e['slot'] and r['itemId']==e['nativeItemId'],'equipment_scaling')
    for r in rows('defenceRows',512):
        require(exact(r,('kind','type','value','source','id','slot')) and name(r['kind']) and name(r['type']) and finite(r['value']) and r['source']=='equipment' and r['slot']==e['slot'] and r['id']==e['nativeItemId'],'equipment_defence')
    for r in rows('ringLinks',1):
        require(exact(r,('kind','slot','itemId','partnerSlot','partnerId','copyCount')) and r['kind']=='ring_reflection' and {r['slot'],r['partnerSlot']}=={'Ring 1','Ring 2'} and integer(r['itemId'],1,1000000) and integer(r['partnerId'],1,1000000) and integer(r['copyCount'],1,256),'equipment_ring')
    require(all(name(x) for x in rows('scalingIssues',7)),'equipment_issues')
    return e

def validate_plan(op,p):
    require(type(op) is str and op in OPERATIONS and type(p) is dict,'operation')
    allowed=OPERATIONS[op]
    require(set(p)<=allowed and (op in ('trade','combined','equipment_compensation') or set(p)==allowed),'plan_fields')
    require(op!='combined' or len(p)>=2,'combined_scope')
    if op=='equipment_compensation':
        require('replacement' in p and ('gem' in p or 'tree' in p or 'edits' in p),'compensation_scope')
    if 'replacement' in p: validate_replacement(p['replacement'])
    if 'item' in p:
        x=p['item'];require(exact(x,('kind','value')),'item_fields')
        require((x['kind']=='life' and integer(x['value'],100,128)) or (x['kind']=='attack_speed' and integer(x['value'],12,16)),'item_roll')
    if 'tree' in p:
        x=p['tree'];require(exact(x,('adds','removes')),'tree_fields')
        a,r=x['adds'],x['removes']
        require(type(a) is list and type(r) is list and 0<len(r)<=2 and len(a)<=len(r),'tree_budget')
        require(all(integer(v,1,2147483647) for v in a+r) and len(set(a+r))==len(a+r),'tree_ids')
    if 'gem' in p:
        x=p['gem'];require(exact(x,'groupIndex gemIndex oldSkillId oldLevel oldQuality level quality gemId'.split()),'gem_fields')
        require(integer(x['groupIndex'],1,24) and integer(x['gemIndex'],1,12) and token(x['oldSkillId']) and integer(x['oldLevel'],1,21) and integer(x['level'],1,21) and integer(x['oldQuality'],0,23) and integer(x['quality'],0,23),'gem_values')
        require(type(x['gemId']) is str and re.fullmatch(r'[A-Za-z0-9_/.-]{1,160}',x['gemId']) is not None,'gem_identity')
    if 'edits' in p:
        edits=p['edits'];require(type(edits) is list and 0<len(edits)<=10,'config_count');seen=set()
        for e in edits:
            require(exact(e,('key','old','new')) and type(e['key']) is str and e['key'] in RULES and e['key'] not in seen,'config_key')
            old,new=RULES[e['key']]
            require(type(e['old']) is type(old) and type(e['new']) is type(new) and (e['old'],e['new'])==(old,new),'config_value');seen.add(e['key'])
    return p

def read_bounded(path,limit):
    require(path.is_file() and not path.is_symlink(),'file_missing')
    with path.open('rb') as f: raw=f.read(limit+1)
    require(0<len(raw)<=limit,'file_size');return raw

class PrivateFileError(ServiceError):
    """Bounded diagnostic; no paths, request content or raw OS messages."""
    def __init__(self,operation,error,attempts):
        self.operation=operation
        self.winerror=getattr(error,'winerror',None)
        self.errno=getattr(error,'errno',None)
        self.attempts=attempts
        super().__init__('private_file_'+operation)


def private_file(operation, fn, deadline=None, check=None, on_retry=None):
    # Retry only private channel file operations, never a signalled calculation.
    # Windows CRT open may expose EACCES without a Win32 error number.
    end=min(time.monotonic()+1.5,deadline) if deadline is not None else time.monotonic()+1.5
    attempts=0
    while True:
        if check is not None: check()
        if deadline is not None and time.monotonic()>=deadline: raise ServiceError('timeout')
        attempts+=1
        try: return fn()
        except OSError as e:
            w=getattr(e,'winerror',None)
            transient=isinstance(e,PermissionError) and (w in (5,32,33) or (w is None and e.errno==errno.EACCES))
            remaining=end-time.monotonic()
            if not transient or attempts>=10 or remaining<=0:
                raise PrivateFileError(operation,e,attempts) from None
            if on_retry is not None: on_retry(operation)
            time.sleep(min(0.025*2**(attempts-1),0.2,remaining))


def atomic(path,data,check=None,on_retry=None):
    tmp=path.with_suffix('.tmp')
    # Never rewrite a partial file, never overwrite a stale temporary file.
    with private_file('temp_open',lambda:tmp.open('xb'),check=check,on_retry=on_retry) as f:
        try: f.write(data);f.flush();os.fsync(f.fileno())
        except OSError as e: raise PrivateFileError('temp_write',e,1) from None
    private_file('request_replace',lambda:os.replace(tmp,path),check=check,on_retry=on_retry)

def git(root,*args):
    env={**os.environ,'GIT_OPTIONAL_LOCKS':'0','GIT_NO_REPLACE_OBJECTS':'1','GIT_NO_LAZY_FETCH':'1','GIT_TERMINAL_PROMPT':'0'}
    # Do not inherit caller's temporary index or Git object redirection.
    for name in ('GIT_DIR','GIT_WORK_TREE','GIT_INDEX_FILE','GIT_OBJECT_DIRECTORY','GIT_ALTERNATE_OBJECT_DIRECTORIES'): env.pop(name,None)
    return subprocess.run(['git','-C',str(root),*args],env=env,check=True,capture_output=True,stdin=subprocess.DEVNULL,timeout=30,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0)).stdout

def committed(root,commit,path):
    info=git(root,'ls-tree',commit,'--',path).rstrip(b'\n')
    m=re.fullmatch(rb'100(?:644|755) blob ([0-9a-f]{40})\t'+re.escape(path.encode()),info)
    require(m is not None,'blob_tree');data=git(root,'cat-file','blob',m[1].decode())
    require(blob(data)==m[1].decode(),'blob_hash');return data

def restore_exact(root,commit,scratch,path):
    expected=committed(root,commit,path);target=scratch/path
    require(target.is_file() and not target.is_symlink(),'staged_file')
    raw=target.read_bytes()
    if raw!=expected:
        require(raw.replace(b'\r\n',b'\n')==expected.replace(b'\r\n',b'\n'),'staged_bytes');target.write_bytes(expected)
    require(target.read_bytes()==expected,'staged_identity')

def reference_item(raw):
    doc=ET.fromstring(raw);items=doc.find('Items');require(items is not None,'item_set')
    matches=[s for s in items.findall('ItemSet') if s.get('id')==items.get('activeItemSet')]
    require(len(matches)==1 and items.get('useSecondWeaponSet')=='false','item_set')
    slots=[s for s in matches[0].findall('Slot') if s.get('name')=='Gloves'];require(len(slots)==1,'slot')
    found=[i for i in items.findall('Item') if i.get('id')==slots[0].get('itemId')];require(len(found)==1 and found[0].text,'item_id')
    text=found[0].text.strip();require(0<len(text.encode())<=4096,'item_size');return text

def validate_query(q):
    """Validate only the bounded native offline glove query, never send it."""
    require(type(q) is dict and set(q) in ({'query','locks','modWeights','selectedCount','missingFlexible','nativeCalls','callbacks','popupUnchanged','scope','nativeThreshold'}, {'query','locks','modWeights','selectedCount','missingFlexible','nativeCalls','callbacks','popupUnchanged','scope','nativeThreshold','inputs'}),'query_schema')
    require(q['scope']=='bounded_native_offline_gloves' and q['callbacks']==1 and q['popupUnchanged'] is True,'query_callback')
    count=q['selectedCount'];require(integer(count,2,6) and q['nativeCalls']==count+2,'query_budget')
    query=q['query'];require(exact(query,('filters','status','stats')) and query['status']=={'option':'available'},'query_shape')
    f=query['filters']
    expected_filters={'type_filters':{'category':{'option':'armour.gloves'},'rarity':{'option':'nonunique'}},'misc_filters':{'mirrored':False},'req_filters':{'lvl':{'max':100}},'socket_filters':{'sockets':{'min':4,'max':4},'links':{'min':4,'max':4}}}
    require(exact(f,expected_filters),'query_filters')
    for key,expected_filter in expected_filters.items():
        group=f[key]
        require(type(group) is dict and set(group) in ({'filters'},{'filters','disabled'}) and group.get('disabled',False) is False and encode(group['filters'])==encode(expected_filter),'query_filters')
    groups=query['stats'];require(type(groups) is list and len(groups)==3 and [g['type'] for g in groups]==['weight','and','not'] and groups[2]['filters'] in ([],{}),'query_groups')
    locks=q['locks'];require(type(locks) is list and len(locks)==2 and {e['kind']:e['min'] for e in locks}=={'strike_coverage':2,'strength_scaling':3},'query_locks')
    require(all(e['classification']=='conservative_preserve_not_proven_essential' and e['method'] in ('exact_catalog','native_hash') and re.fullmatch(r'implicit\.stat_\d+',e['tradeId']) for e in locks),'query_lock_id')
    required=[{'id':e['tradeId'],'value':{'min':e['min']}} for e in locks]
    require(groups[1]['filters']==required and len({e['id'] for e in required})==2,'query_required')
    ws=q['modWeights'];wf=groups[0]['filters'];threshold=groups[0]['value']['min']
    require(finite(threshold) and threshold==q['nativeThreshold'] and 1<=len(wf)<=len(ws)<=count,'query_threshold')
    ids=[x['id'] for x in wf];require(len(ids)==len(set(ids)) and not set(ids)&{e['id'] for e in required},'query_duplicate')
    require(all(re.fullmatch(r'(explicit\.stat_\d+|pseudo\.pseudo_[a-z_]+)',e['id']) and finite(e['value']['weight']) and e['value']['weight']>0 for e in wf),'query_weight')
    require(all(finite(e['weight']) and e['weight']>0 and finite(e['meanStatDiff']) and e['meanStatDiff']>0 and e['invert'] is False for e in ws),'query_native_weight')
    pseudo={'explicit.stat_4080418644':'pseudo.pseudo_total_strength','explicit.stat_2923486259':'pseudo.pseudo_total_chaos_resistance'}
    expected={pseudo.get(e['tradeId'],e['tradeId']):e['weight'] for e in ws}
    require(set(ids)==set(expected) and all(math.isclose(e['value']['weight'],expected[e['id']],rel_tol=1e-9,abs_tol=1e-9) for e in wf),'query_projection')
    require(len(encode(query,16384))<=16384,'query_size');return q

def validate_row(row,op):
    require(type(row) is dict and row.get('status') in ('measured','rejected','blocked') and finite(row.get('cpuMs')) and row['cpuMs']>=0,'row')
    base={'status','cpuMs','preservation','unchanged'}
    require(integer(row.get('preservation'),0,7) and type(row.get('unchanged')) is bool,'preservation_type')
    if row['status']=='blocked':
        require(set(row)==base|{'reason','category','errorLine'} and all(integer(row[k],0,1000000) for k in ('reason','category','errorLine')),'blocked_shape');return row
    require(row['preservation']==7 and row['unchanged'] is True,'preservation')
    if row['status']=='rejected':
        require(set(row)==base|{'reason'} and integer(row['reason'],1,999),'rejection');return row
    if op=='trade':
        require(set(row)==base|{'query'},'query_row');validate_query(row['query']);return row
    req=base|{'metrics','evidence','mechanics','conditions','inputs','dependencyChecks','nativeTradeScore'}
    if op in ('equipment','equipment_compensation'):
        req=req|{'equipmentEvidence'};validate_equipment_evidence(row.get('equipmentEvidence'))
    require(set(row) in (req,req|{'points'}),'metric_row')
    m=row['metrics'];require(exact(m,METRICS) and all(finite(x) for x in m.values()) and m['CombinedDPS']>0 and m['TotalEHP']>0,'metrics')
    e=row['evidence'];require(type(e) is dict and STABLE<=set(e) and all(finite(v) for v in e.values()),'evidence')
    require(e['AIGemMainSkillMet']==e['AIGemItemsMet']==1 and integer(e['AIResourceSkillCount'],1,24) and e['AIResourceSkillCount']==e['AIResourceCalculatedCount'],'native_identity')
    mechanics=row['mechanics'];require(type(mechanics) is dict and mechanics.get('complete')==1 and type(mechanics.get('rows')) is list and len(mechanics['rows'])==e['AIResourceSkillCount'] and sum(x.get('main')==1 for x in mechanics['rows'])==1 and 'identities' not in mechanics,'resources')
    c=row['conditions'];require(exact(c,('flags','stats','capabilities','sourceEvidence','issues','uptime')) and c['uptime']=='unverified','condition_evidence')
    require(type(c['flags']) is dict and type(c['stats']) is dict and all(finite(x) for x in c['stats'].values()),'condition_values')
    d=row['dependencyChecks'];require(exact(d,('CanGainRage','CanHaveSoulEater','CanWither','mainManaException','activation','changedSupport')) and all(type(x) is bool for x in d.values()),'dependencies')
    require(type(row['inputs']) is dict and set(row['inputs'])<=set(RULES) and finite(row['nativeTradeScore']),'score')
    if 'points' in row:
        p=row['points'];require(exact(p,'pointsAfter pointsUsed pointCeiling refundsRequired pointsAdded confirmedFree'.split()) and all(integer(x,0,1000) for x in p.values()) and p['pointsAfter']==p['pointsUsed']+p['pointsAdded']-p['refundsRequired'] and p['pointsAfter']<=p['pointCeiling'],'point_evidence')
    return row

def safe_env(scratch):
    env={k:os.environ[k] for k in ('SystemRoot','WINDIR') if k in os.environ}
    env.update(TEMP=str(scratch),TMP=str(scratch),LOCALAPPDATA=str(scratch/'private'),APPDATA=str(scratch/'private'),USERPROFILE=str(scratch/'private'),PATH=str(scratch/'runtime'))
    return env

class NativeService:
    """Use as a context manager; call request from exactly one owner thread.
    cancel() may be called from a different thread; it is destructive, never
    replays an interrupted request. A fresh instance is required after failure.
    """
    def __init__(self,root,commit,reference,input_sha, startup_timeout=240):
        self.root=Path(root).resolve();self.commit=commit;self.reference=Path(reference).resolve();self.input_sha=input_sha
        require(hexid(commit,40) and hexid(input_sha,64),'identity');require(os.name=='nt','windows_required')
        require(finite(startup_timeout) and 0<startup_timeout<=240,'startup_timeout')
        self.startup_timeout=startup_timeout;self.context=uuid.uuid4().hex;self.sequence=0;self.state='new';self.process=None;self.temp=None;self.scratch=None
        self.cancelled=threading.Event();self.inflight=threading.Event();self.stop=threading.Event();self.owner=threading.get_ident();self.last_activity=time.monotonic();self.created=self.last_activity;self.watchdog=None;self.reason=None
        self.lock=threading.RLock();self.ready=None;self.fileRetries={};self.ioPhase='new'
    def check_owner(self): require(threading.get_ident()==self.owner,'single_owner')
    def verify_context(self):
        require(git(self.root,'rev-parse','HEAD').strip().decode()==self.original_head,'head_changed')
        require(not git(self.root,'status','--porcelain','--untracked-files=no'),'source_dirty')
        require(sha(probe.read_xml(self.reference))==self.input_sha,'reference_changed')
        require(git(self.root,'rev-parse',self.commit+'^{tree}').strip().decode()==self.engine_tree,'tree_changed')
    @property
    def identity(self): return {'version':1,'context':self.context,'sourceCommit':self.commit,'engineTree':self.engine_tree,'inputSHA256':self.input_sha}
    def _terminate(self,reason):
        with self.lock:
            self.reason=self.reason or reason
            if self.state not in ('closed','cancelled','blocked'):
                self.state='cancelled' if reason=='cancelled' else 'blocked'
            p=self.process
            if p is not None:
                if p.poll() is None:
                    try: p.kill()
                    except ProcessLookupError: pass
                p.wait(timeout=15)
                if p.stdin is not None and not p.stdin.closed: p.stdin.close()
    def cancel(self):
        with self.lock:
            if self.state in ('closed','cancelled','blocked'): return
            self.cancelled.set();self._terminate('cancelled')
    def _watch(self):
        while not self.stop.wait(.1):
            with self.lock:
                if self.state in ('closed','cancelled','blocked'): return
                now=time.monotonic()
                if now-self.created>SESSION_SECONDS or (self.state=='ready' and now-self.last_activity>IDLE_SECONDS):
                    self._terminate('context_expired');return
    def _accept(self, state):
        # Caller holds lock; no cancelled/expired result may reopen the context.
        require(not self.cancelled.is_set(),'cancelled')
        require(self.reason is None,self.reason or 'state')
        require(self.state in ('starting','busy'),'state')
        if state=='ready': require(self.process is not None and self.process.poll() is None,'worker_exit')
        self.state=state;self.last_activity=time.monotonic();self.inflight.clear()
    def _check_channel(self):
        if self.cancelled.is_set(): raise ServiceError('cancelled')
        if self.reason: raise ServiceError(self.reason)
    def _file_retry(self,operation):
        self.fileRetries[operation]=self.fileRetries.get(operation,0)+1
    def _wait(self,name,deadline):
        # A completed native operation may be read and removed, never dispatched again.
        labels={'service-ready.json':'ready','service-busy.json':'busy','service-result.json':'result'}
        label=labels[name];path=self.scratch/name
        self.ioPhase=label+'_wait'
        while True:
            self._check_channel()
            if time.monotonic()>=deadline: raise ServiceError('timeout')
            if private_file(label+'_stat',path.is_file,deadline,self._check_channel,self._file_retry):
                self.ioPhase=label+'_read'
                raw=private_file(label+'_read',lambda:read_bounded(path,MAX_RESULT),deadline,self._check_channel,self._file_retry)
                value=decode(raw)
                self.ioPhase=label+'_remove'
                private_file(label+'_remove',path.unlink,deadline,self._check_channel,self._file_retry)
                return value
            if self.process.poll() is not None: raise ServiceError('worker_exit')
            time.sleep(.01)
    def __enter__(self):
        self.check_owner()
        with self.lock:
            require(self.state=='new','state');self.state='starting'
        try:
            raw=probe.read_xml(self.reference);require(sha(raw)==self.input_sha,'reference_identity')
            self.original_head=git(self.root,'rev-parse','HEAD').strip().decode();self.engine_tree=git(self.root,'rev-parse',self.commit+'^{tree}').strip().decode();require(hexid(self.engine_tree,40),'tree')
            self.verify_context();require(shutil.disk_usage(tempfile.gettempdir()).free>=3*1024**3,'scratch_space')
            self.temp=tempfile.TemporaryDirectory(prefix='pob-native-service-');self.scratch=Path(self.temp.name)
            cold=time.perf_counter()
            # Stage via a fixed trusted helper using local-only Git operations.
            probe_copy=self.scratch/'ai_reference_probe.py';probe_copy.write_bytes(committed(self.root,self.commit,'tools/ai_reference_probe.py'))
            staging_env=safe_env(self.scratch);staging_env['PATH']=os.environ.get('PATH','');staging_env.update(GIT_NO_REPLACE_OBJECTS='1',GIT_NO_LAZY_FETCH='1',GIT_OPTIONAL_LOCKS='0',GIT_TERMINAL_PROMPT='0',GIT_ALLOW_PROTOCOL='file',GIT_CONFIG_NOSYSTEM='1',GIT_CONFIG_GLOBAL=os.devnull)
            stage_code='import sys;from pathlib import Path;sys.path.insert(0,sys.argv[1]);import ai_reference_probe as p;p.stage_checkout(Path(sys.argv[2]),Path(sys.argv[1]),sys.argv[3]);p.prepare_jewel_tables(Path(sys.argv[1]))'
            child=subprocess.run([sys.executable,'-I','-B','-c',stage_code,str(self.scratch),str(self.root),self.commit],env=staging_env,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=240,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
            require(child.returncode==0,'stage_failed')
            for path in ('src/Modules/AINativeService.lua','src/Modules/AINativeServiceWorker.lua','src/Modules/Calcs.lua','src/Classes/TradeQuery.lua','src/Classes/TradeQueryGenerator.lua','src/Data/QueryMods.lua','src/Data/TradeSiteStats.lua','runtime/lua51.dll'):
                restore_exact(self.root,self.commit,self.scratch,path)
            # Host bytes are from the candidate commit, not an arbitrary working copy.
            host=self.scratch/'service-host.py';host.write_bytes(committed(self.root,self.commit,'tools/ai_native_service_worker.py'))
            (self.scratch/'reference-input.xml').write_bytes(raw)
            self.ioPhase='context_write'
            atomic(self.scratch/'service-context.json',encode({**self.identity,'originalItem':reference_item(raw)}),self._check_channel,self._file_retry)
            with self.lock:
                require(not self.cancelled.is_set(),'cancelled')
                self.process=subprocess.Popen([sys.executable,'-I','-B',str(host)],cwd=self.scratch/'src',env=safe_env(self.scratch),stdin=subprocess.PIPE,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
            self.watchdog=threading.Thread(target=self._watch,daemon=True);self.watchdog.start()
            r=self._wait('service-ready.json',time.monotonic()+self.startup_timeout)
            require(exact(r,set(self.identity)|{'status','baseline','assessment','authoritativeTargets','recommendationEligible','marketNetwork'}) and all(r[k]==v for k,v in self.identity.items()) and r['status']=='ready' and r['authoritativeTargets'] is False and r['recommendationEligible'] is False and r['marketNetwork']=='disabled','handshake')
            require(validate_row(r['baseline'],'calcs')['status']=='measured','baseline');require(probe.validate_report(r['assessment'])['status']=='probe_ok','assessment')
            for k in METRICS: require(math.isclose(r['baseline']['metrics'][k],r['assessment']['metrics'][k],rel_tol=1e-8,abs_tol=1e-6),'assessment_parity')
            self.verify_context()
            with self.lock:
                self._accept('ready');self.ready=r;self.cold_ms=(time.perf_counter()-cold)*1000
            return self
        except BaseException:
            self._terminate('startup_failed');self._cleanup();raise
    def request(self,op,plan=None,candidate_id='baseline',timeout=30):
        self.check_owner();require(token(candidate_id),'candidate_id');require(finite(timeout) and 0<timeout<=120,'timeout_bound')
        with self.lock: require(self.state=='ready','state')
        plan={} if plan is None else plan;validate_plan(op,plan)
        require(self.sequence<MAX_JOBS-1 or (self.sequence==MAX_JOBS-1 and op=='close'),'request_budget')
        start=time.perf_counter()
        with self.lock:
            require(self.state=='ready' and not self.cancelled.is_set() and self.reason is None,'state')
            self.inflight.clear();self.state='busy'
        try:
            self.ioPhase='verify_before_request'
            self.verify_context();self.sequence+=1
            message={**self.identity,'sequence':self.sequence,'candidateId':candidate_id,'operation':op,'plan':plan}
            digest=sha(encode(message));message['requestSHA256']=digest
            self.ioPhase='request_write'
            atomic(self.scratch/'service-request.json',encode(message),self._check_channel,self._file_retry)
            deadline=time.monotonic()+timeout
            with self.lock:
                require(not self.cancelled.is_set(),'cancelled');require(self.reason is None,self.reason or 'state')
                self.ioPhase='signal_request'
                self.process.stdin.write(b'R');self.process.stdin.flush()
            ack=self._wait('service-busy.json',deadline)
            require(ack=={'version':1,'context':self.context,'sequence':self.sequence,'requestSHA256':digest,'status':'busy'},'busy_identity');self.inflight.set()
            r=self._wait('service-result.json',deadline)
            require(exact(r,set(self.identity)|{'sequence','candidateId','operation','requestSHA256','row','authoritativeTargets','recommendationEligible','marketNetwork'}) and all(r[k]==v for k,v in self.identity.items()) and r['sequence']==self.sequence and r['candidateId']==candidate_id and r['operation']==op and r['requestSHA256']==digest and r['authoritativeTargets'] is False and r['recommendationEligible'] is False and r['marketNetwork']=='disabled','response_identity')
            self.ioPhase='validate_result'
            row=validate_row(r['row'],op);require(row['status']!='blocked','native_guard')
            if op in ('equipment','equipment_compensation') and row['status']=='measured':
                require(all(row['equipmentEvidence'][k]==plan['replacement'][k] for k in ('slot','itemSHA256')),'replacement_result_identity')
            self.ioPhase='verify_after_request'
            require(not self.cancelled.is_set(),'cancelled');self.verify_context()
            self.ioPhase='scratch_reference_read'
            scratch_raw=private_file('scratch_reference_read',lambda:probe.read_xml(self.scratch/'reference-input.xml'),check=self._check_channel,on_retry=self._file_retry)
            require(sha(scratch_raw)==self.input_sha,'scratch_reference_changed')
            if op=='close':
                self.ioPhase='shutdown_wait'
                self.process.wait(timeout=15);require(self.process.returncode==0,'shutdown_exit')
                self.ioPhase='shutdown_read'
                final=decode(private_file('shutdown_read',lambda:read_bounded(self.scratch/'reference-result.json',MAX_RESULT),check=self._check_channel,on_retry=self._file_retry));require(probe.validate_report(final)['status']=='probe_ok','shutdown_report')
            with self.lock:
                self._accept('closed' if op=='close' else 'ready')
                r['wallMs']=(time.perf_counter()-start)*1000;self.ioPhase='accepted'
            return r
        except BaseException as e:
            # Preserve the failing stage even if process termination also fails.
            self.inflight.clear();self._terminate(str(e) if isinstance(e,ServiceError) else 'request_failed');raise
    def _cleanup(self):
        self.stop.set()
        if self.watchdog is not None and self.watchdog is not threading.current_thread(): self.watchdog.join(timeout=2)
        if self.process is not None and self.process.stdin is not None and not self.process.stdin.closed: self.process.stdin.close()
        if self.temp is not None: self.temp.cleanup();self.temp=None
    def close(self):
        self.check_owner()
        try:
            if self.state=='ready': self.request('close',timeout=30)
        finally:
            if self.process is not None and self.process.poll() is None: self._terminate('closed_without_ack')
            self._cleanup()
    def __exit__(self,typ,val,tb):
        if typ is not None:
            self._terminate('context_error');self._cleanup()
        else: self.close()
