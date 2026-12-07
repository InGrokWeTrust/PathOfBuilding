"""Read-only local development validation reports. No mailbox or network.

The PoB suite emits a bounded diagnostic summary in its private session.
The launcher copies that summary atomically after schema/commit validation.
This is not a target approval, a live market receipt or independent proof.
"""
import argparse
import json
from itertools import islice
import stat
import math
import os
from pathlib import Path
import re
import tempfile
import time

from ai_reference_cache import checked_directory, regular, hex_value, unique, bad_constant, encode

REPORT = "validation-report-v1.json"
MAX_BYTES = 32768
STAGES = ("equipment", "modifiers", "compounds", "alternatives", "variants")
COUNTS = {"attempted", "measured", "cached", "zeroDPS", "unavailable"}
SLOTS = {"Weapon 1", "Weapon 2", "Helmet", "Body Armour", "Gloves", "Boots",
         "Amulet", "Ring 1", "Ring 2", "Ring 3", "Belt"}
STATUSES = {"no_measured_loss", "performance_loss", "mechanic_failure", "unknown_viability",
            "context_changed", "changed_skill_or_enemy", "native_unavailable",
            "equipment_identity", "evidence", "metric"}
REASONS = {"none", "experiment_blocked", "invalid_stage", "step_limit", "validation_exception"}

def integer(v, low, high):
    return type(v) is int and low <= v <= high

def number(v):
    return type(v) in (float, int) and 0 < v < 1e15 and math.isfinite(v)

def exact(v, keys):
    if type(v) is not dict or set(v) != keys:
        raise ValueError("schema")

def validate(value, commit, now):
    exact(value, {"version","status","reason","sourceCommit","inputSHA256","startedAt","finishedAt",
                  "benchmarkDPS","benchmarkEHP","authoritativeTargets","marketConfirmed",
                  "recommendationEligible","inventory","variantResults"} | set(STAGES))
    if (type(value["version"]) is not int or value["version"] != 1
            or value["status"] not in ("complete","blocked") or value["reason"] not in REASONS
            or (value["status"]=="complete")!=(value["reason"]=="none")
            or not hex_value(commit,40) or value["sourceCommit"]!=commit
            or not hex_value(value["inputSHA256"],64)
            or not integer(value["startedAt"],1,now+60)
            or not integer(value["finishedAt"],value["startedAt"],now+60)
            or not number(value["benchmarkDPS"]) or not number(value["benchmarkEHP"])
            or value["authoritativeTargets"] is not False
            or not integer(value["marketConfirmed"],0,0) or not integer(value["recommendationEligible"],0,0)):
        raise ValueError("identity")
    inv=value["inventory"]
    exact(inv, {"total","deferred","pending","critical"})
    if (not all(integer(v,0,1024) for v in inv.values())
            or inv["deferred"]+inv["pending"]>inv["total"] or inv["critical"]>inv["total"]):
        raise ValueError("inventory")
    if value["status"]=="complete" and inv["pending"]!=0:
        raise ValueError("pending")
    for k in STAGES:
        q=value[k]
        exact(q,COUNTS)
        if (not all(integer(v,0,1024 if k=="modifiers" else 128) for v in q.values())
                or q["attempted"]!=q["measured"]+q["zeroDPS"]+q["unavailable"]
                or q["cached"]>q["measured"]):
            raise ValueError("counts")
    if value["modifiers"]["attempted"]>inv["total"]:
        raise ValueError("modifier_coverage")
    rows=value["variantResults"]
    # dkjson may represent an empty Lua sequence as an empty object.
    if rows=={}:
        rows=[]
        value=dict(value,variantResults=rows)
    if type(rows) is not list or len(rows)>12 or len(rows)!=value["variants"]["attempted"]:
        raise ValueError("variants")
    measured=cached=zero=0
    for r in rows:
        required={"slot","name","status","cached"}
        if type(r) is not dict or set(r)-required-{"mechanical"} not in (set(),{"dps","ehp"},{"zeroDPS"}):
            raise ValueError("variant_schema")
        if (not required<=set(r) or r["slot"] not in SLOTS or not isinstance(r["name"],str)
                or not 0<len(r["name"])<=120 or re.search(r"[\x00-\x1f\x7f<>^]",r["name"])
                or r["status"] not in STATUSES or type(r["cached"]) is not bool):
            raise ValueError("variant_identity")
        if "mechanical" in r:
            e=r["mechanical"]
            exact(e,{"required","matched","criticalMissing"})
            if (not integer(e["required"],0,1024) or not integer(e["matched"],0,e["required"])
                    or not integer(e["criticalMissing"],0,e["required"]-e["matched"])):
                raise ValueError("mechanical")
        if "dps" in r:
            if not number(r["dps"]) or not number(r["ehp"]):
                raise ValueError("variant_metric")
            measured+=1;cached+=int(r["cached"])
        elif r["cached"]:
            raise ValueError("variant_cache")
        elif "zeroDPS" in r:
            if r["zeroDPS"] is not True or r["status"]!="native_unavailable":
                raise ValueError("zero")
            zero+=1
    if (measured,cached,zero)!=(value["variants"]["measured"],value["variants"]["cached"],value["variants"]["zeroDPS"]):
        raise ValueError("variant_counts")
    return value

def read_file(path, commit, now):
    if not regular(path):
        raise ValueError("report_path")
    with path.open("rb") as f:
        raw=f.read(MAX_BYTES+1)
    if not 0<len(raw)<=MAX_BYTES:
        raise ValueError("report_size")
    return validate(json.loads(raw,object_pairs_hook=unique,parse_constant=bad_constant),commit,now)

def collect(directory, root, commit, now=None):
    """Private session result only. No arbitrary path provided by a receipt."""
    now=int(time.time()) if now is None else now
    root=Path(root)
    directory=Path(directory)
    if directory.parent!=root or not re.fullmatch(r"reference-session-[A-Za-z0-9_-]+",directory.name):
        return False
    try:
        checked_directory(root);checked_directory(directory)
        source=directory/"validation-report.json"
        if not source.is_file():
            return False
        value=read_file(source,commit,now)
        if now-value["finishedAt"]>3600:
            return False
        target=root/REPORT
        if (target.exists() or target.is_symlink()) and not regular(target):
            return False
        raw=encode(value)
        if len(raw)>MAX_BYTES:
            return False
        draft=None
        try:
            with tempfile.NamedTemporaryFile(dir=root,prefix="validation-",suffix=".tmp",delete=False) as f:
                draft=Path(f.name);f.write(raw);f.flush();os.fsync(f.fileno())
            os.replace(draft,target);draft=None
        finally:
            if draft is not None:
                draft.unlink(missing_ok=True)
        return True
    except (OSError, ValueError, TypeError, KeyError, OverflowError):
        return False

PROGRESS_FIELDS = {"version","status","sourceCommit","inputSHA256","startedAt","observedAt",
                   "steps","batchAttempted","batchTotal","modifierRows","modifierInventory",
                   "cachedCoverage","authoritativeTargets","marketConfirmed"}

def validate_progress(value, commit, now):
    exact(value, PROGRESS_FIELDS)
    if (type(value["version"]) is not int or value["version"] != 1
            or value["status"] not in (*STAGES,"complete","blocked")
            or not hex_value(commit,40) or value["sourceCommit"] != commit
            or not hex_value(value["inputSHA256"],64)
            or not integer(value["startedAt"],1,now+60)
            or not integer(value["observedAt"],value["startedAt"],now+60)
            or not integer(value["steps"],0,20001)
            or not integer(value["batchTotal"],0,128)
            or not integer(value["batchAttempted"],0,value["batchTotal"])
            or not integer(value["modifierInventory"],0,1024)
            or not integer(value["modifierRows"],0,value["modifierInventory"])
            or not integer(value["cachedCoverage"],0,2048)
            or value["authoritativeTargets"] is not False
            or not integer(value["marketConfirmed"],0,0)):
        raise ValueError("progress_schema")
    return value

def plain_directory(path):
    st=path.lstat()
    return (stat.S_ISDIR(st.st_mode) and not path.is_symlink()
            and not getattr(st,"st_file_attributes",0)&0x400)

def read_progress(root,commit,now):
    """Read the two bounded progress slots; never read XML, approval or logs.

    Keep a live snapshot separate from the final validated report. A stale
    nonterminal snapshot is not evidence that a worker is still running.
    """
    root=Path(root)
    if not plain_directory(root):
        return None
    newest=None
    for directory in islice(root.iterdir(),2048):
        try:
            if not re.fullmatch(r"reference-session-[A-Za-z0-9_-]+",directory.name) or not plain_directory(directory):
                continue
        except OSError:
            continue
        for slot in (1,2):
            try:
                p=directory/f"validation-progress-{slot}.json"
                if not regular(p):
                    continue
                with p.open("rb") as f:
                    raw=f.read(4097)
                if not 0<len(raw)<=4096:
                    continue
                value=validate_progress(json.loads(raw,object_pairs_hook=unique,parse_constant=bad_constant),commit,now)
                limit=3600 if value["status"] in ("complete","blocked") else 60
                if now-value["observedAt"]>limit:
                    continue
                key=(value["startedAt"],value["observedAt"],value["steps"])
                if newest is None or key>newest[0]:
                    newest=(key,value)
            except (OSError,ValueError,TypeError,KeyError,OverflowError):
                continue
    return newest[1] if newest else None

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--expected-commit",required=True)
    p.add_argument("--progress",action="store_true",help="Show current local progress even before completion")
    args=p.parse_args()
    try:
        if not hex_value(args.expected_commit,40):
            raise ValueError("commit")
        root=Path(os.environ["LOCALAPPDATA"])/"PoBTradeBridge"
        # Do not create a directory or read approval state in this CLI.
        if not plain_directory(root):
            raise ValueError("root")
        now=int(time.time())
        progress=read_progress(root,args.expected_commit,now)
        value=None
        try:
            value=read_file(root/REPORT,args.expected_commit,now)
            if now-value["finishedAt"]>86400:
                value=None
        except (OSError,ValueError,TypeError,KeyError,OverflowError):
            pass
        if progress and (args.progress or value is None or progress["startedAt"]>value["startedAt"]):
            print(json.dumps(dict(progress,reportKind="progress",
                                  finalReportAvailable=bool(value and value["startedAt"]==progress["startedAt"])),
                             indent=2,allow_nan=False))
            return 0 if progress["status"] not in ("blocked",) else 1
        if value is None:
            raise ValueError("report_unavailable")
        print(json.dumps(value,indent=2,allow_nan=False))
        return 0 if value["status"]=="complete" else 1
    except (OSError, ValueError, KeyError, TypeError, OverflowError):
        print('{"status":"report_unavailable_or_stale"}')
        return 1

if __name__=="__main__":
    raise SystemExit(main())
