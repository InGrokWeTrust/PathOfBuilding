"""Read-only mirror of a separately operated PRIVATE economy backend.

Only GitHub CLI GET calls; never contact poe.ninja from the desktop, use the
trade mailbox, upload build data, or invoke a workflow. Explicit local opt-in.
"""
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import threading
import time

from ai_reference_economy import (EconomyError, SOURCE, CATEGORIES, MAX_OUTPUT,
    integer, price, text, unique_keys, invalid_constant)
from ai_reference_economy_service import atomic, SNAPSHOT

ENABLED_ENV="POB_AI_ECONOMY_ENABLED"
REPO_ENV="POB_AI_ECONOMY_REPO"
POLL_SECONDS=300
REMOTE_PATH="economy/"+SNAPSHOT
MAX_GH=4*1024*1024


def repository(value):
    return (type(value) is str and len(value)<=160
            and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_.-]{1,100}",value)
            and value.split("/")[1] not in (".","..")
            and value.lower() not in ("ingrokwetrust/pob-trade-exchange",
                                      "ingrokwetrust/pathofbuilding"))


def gh_get(path):
    proc=subprocess.run(["gh","api","--hostname","github.com","--method","GET",
        "-H","Accept: application/vnd.github.object+json" if "/contents/" in path else "Accept: application/vnd.github+json",path],
        stdin=subprocess.DEVNULL,capture_output=True,timeout=15,
        creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
    if proc.returncode or not 0<len(proc.stdout)<=MAX_GH:
        raise EconomyError("backend_unavailable")
    return json.loads(proc.stdout,object_pairs_hook=unique_keys,parse_constant=invalid_constant)


def exact_fields(value,fields):
    return type(value) is dict and set(value)==set(fields.split())


def validate_snapshot(data,now):
    if (not exact_fields(data,"version source leagueId league validatedAt realm patch items currency")
            or type(data["version"]) is not int or data["version"]!=1
            or data["source"]!=SOURCE or not text(data["leagueId"],80)
            or not text(data["league"],80) or data["realm"]!="unverified"
            or data["patch"]!="unverified" or not integer(data["validatedAt"],1,now)
            or now-data["validatedAt"]>1800 or type(data["items"]) is not list
            or len(data["items"])>6000 or type(data["currency"]) is not dict):
        raise EconomyError("snapshot_schema")
    seen=set()
    for row in data["items"]:
        if (not exact_fields(row,"id category name base corruption links variant chaos count listingCount")
                or row["category"] not in CATEGORIES or not integer(row["id"],1,10**12)
                or not text(row["name"]) or not text(row["base"])
                or not integer(row["corruption"],-1,1) or not integer(row["links"],0,6)
                or not (row["variant"]=="" or text(row["variant"]))
                or not price(row["chaos"]) or not integer(row["count"],3,10**7)
                or not integer(row["listingCount"],3,10**7)):
            raise EconomyError("snapshot_row")
        key=(row["category"],row["id"])
        if key in seen:
            raise EconomyError("snapshot_duplicate")
        seen.add(key)
    if any(k not in ("divine","mirror") or not price(v) for k,v in data["currency"].items()):
        raise EconomyError("snapshot_currency")
    return data


def download(repo,*,get=gh_get,clock=time.time,stopped=lambda:False):
    if not repository(repo):
        raise EconomyError("backend_repository")
    def checked(path):
        if stopped():
            raise EconomyError("stopped")
        return get(path)
    path="repos/"+repo
    meta=checked(path)
    if (type(meta) is not dict or meta.get("private") is not True
            or meta.get("visibility")!="private" or meta.get("default_branch")!="main"
            or type(meta.get("full_name")) is not str or meta["full_name"].lower()!=repo.lower()
            or meta.get("archived") is not False):
        raise EconomyError("backend_not_private")
    info=checked(path+"/contents/"+REMOTE_PATH+"?ref=main")
    if (type(info) is not dict or info.get("type")!="file" or info.get("path")!=REMOTE_PATH
            or not integer(info.get("size"),1,MAX_OUTPUT)
            or type(info.get("sha")) is not str or not re.fullmatch(r"[0-9a-f]{40}",info["sha"])):
        raise EconomyError("backend_file")
    oid=info["sha"]
    blob=checked(path+"/git/blobs/"+oid)
    if (type(blob) is not dict or blob.get("sha")!=oid or blob.get("encoding")!="base64"
            or blob.get("size")!=info["size"] or type(blob.get("content")) is not str
            or len(blob["content"])>MAX_GH):
        raise EconomyError("backend_blob")
    raw=base64.b64decode(blob["content"].replace("\n",""),validate=True)
    if len(raw)!=info["size"] or hashlib.sha1(b"blob "+str(len(raw)).encode()+b"\0"+raw).hexdigest()!=oid:
        raise EconomyError("backend_digest")
    data=json.loads(raw,object_pairs_hook=unique_keys,parse_constant=invalid_constant)
    return validate_snapshot(data,int(clock()))


class EconomyMirror:
    def __init__(self,root,*,environ=None,get=gh_get,clock=time.time):
        env=os.environ if environ is None else environ
        self.root=Path(root)
        self.repo=env.get(REPO_ENV)
        self.enabled=env.get(ENABLED_ENV)=="1" and bool(repository(self.repo))
        self.get,self.clock=get,clock
        self.stop=threading.Event()
        self.thread=None
        self.last_error=None

    def poll(self):
        if not self.enabled or self.stop.is_set():
            return False
        try:
            result=download(self.repo,get=self.get,clock=self.clock,stopped=self.stop.is_set)
            if self.stop.is_set():
                return False
            atomic(self.root/SNAPSHOT,result,MAX_OUTPUT)
            self.last_error=None
            return True
        except Exception:
            self.last_error="backend_snapshot_unavailable"
            # Leave last good snapshot untouched; the Lua view expires it.
            return False

    def run(self):
        while not self.stop.is_set():
            self.poll()
            self.stop.wait(POLL_SECONDS)

    def start(self):
        if self.enabled and self.thread is None:
            self.thread=threading.Thread(target=self.run,name="reference-economy-mirror",daemon=False)
            self.thread.start()

    def close(self):
        self.stop.set()
        if self.thread is not None:
            self.thread.join()
            self.thread=None
