"""Shared private backend state and atomic aggregate snapshot publication.

Run ONLY on the approved private backend host, not inside PoB or its launcher.
No upstream requests until enabled with a real descriptive app/contact identity.
No user build, account, raw upstream response or credentials in stored state.
"""
import json
import os
from pathlib import Path
import tempfile
import time
from urllib.parse import urlencode
from ai_reference_economy import (Backend, EconomyError, HOST, CATEGORIES,
    MIN_REFRESH, MAX_OUTPUT, integer, text, price, unique_keys, invalid_constant,
    leagues, item_rows, currency_rows)

STATE_LIMIT=4*1024*1024
STATE="backend-state-v1.json"
SNAPSHOT="public-economy-v1.json"


def encode(obj):
    return json.dumps(obj,ensure_ascii=True,allow_nan=False,
                      separators=(",",":"),sort_keys=True).encode("ascii")


def load_file(path, limit):
    if path.is_symlink():
        raise EconomyError("file_link")
    with path.open("rb") as f:
        raw=f.read(limit+1)
    if not 0<len(raw)<=limit:
        raise EconomyError("file_limit")
    return json.loads(raw,object_pairs_hook=unique_keys,parse_constant=invalid_constant)


def atomic(path,obj,limit):
    data=encode(obj)
    if len(data)>limit or path.is_symlink():
        raise EconomyError("file_limit")
    draft=None
    try:
        with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as f:
            draft=Path(f.name);f.write(data);f.flush();os.fsync(f.fileno())
        os.replace(draft,path)
        draft=None
    finally:
        if draft is not None:
            draft.unlink(missing_ok=True)


def routes(league_id):
    out={HOST+"/leagues":("leagues",None)}
    for c in CATEGORIES:
        out[HOST+"/stash/current/item/overview?"+urlencode({"league":league_id,"type":c})]=("item",c)
    out[HOST+"/stash/current/currency/overview?"+urlencode({"league":league_id,"type":"Currency"})]=("currency",None)
    return out


def reduce_payload(route,payload):
    kind,cat=route
    if kind=="leagues":
        return [{"id":k,"name":v} for k,v in leagues(payload).items()]
    if kind=="currency":
        names={"divine":"Divine Orb","mirror":"Mirror of Kalandra"}
        return {"lines":[{"currencyTypeName":names[k],"chaosEquivalent":v}
                         for k,v in currency_rows(payload).items()]}
    result=[]
    for v in item_rows(cat,payload):
        row={"id":v["id"],"name":v["name"],"baseType":v["base"],"itemClass":3,
             "chaosValue":v["chaos"],"links":v["links"],"variant":v["variant"],
             "count":v["count"],"listingCount":v["listingCount"]}
        if v["corruption"]!=-1:
            row["corrupted"]=bool(v["corruption"])
        result.append(row)
    return {"lines":result}


def state_for(backend,league_id,league_name):
    known=routes(league_id)
    cached={}
    for url,(payload,etag,expires,validated) in backend.cache.items():
        if url not in known:
            raise EconomyError("state_route")
        cached[url]={"payload":reduce_payload(known[url],payload),"etag":etag,
                     "expires":expires,"validated":validated}
    return {"version":1,"leagueId":league_id,"league":league_name,"blocked":backend.blocked,
            "cache":cached,"nextAttempt":backend.next_attempt}


def restore(backend,state,league_id,league_name,now):
    known=routes(league_id)
    if (type(state) is not dict or set(state)!={"version","leagueId","league","blocked","cache","nextAttempt"}
            or type(state["version"]) is not int or state["version"]!=1
            or state["leagueId"]!=league_id or state["league"]!=league_name
            or type(state["blocked"]) is not bool or type(state["cache"]) is not dict
            or type(state["nextAttempt"]) is not dict
            or not set(state["cache"])<=set(known) or not set(state["nextAttempt"])<=set(known)):
        raise EconomyError("state_identity")
    cache={}
    for url,v in state["cache"].items():
        if (type(v) is not dict or set(v)!={"payload","etag","expires","validated"}
                or type(v["etag"]) is not str or len(v["etag"])>256
                or any(ord(c)<32 or ord(c)==127 for c in v["etag"])
                or not integer(v["validated"],1,now)
                or not integer(v["expires"],v["validated"]+MIN_REFRESH,10**12)):
            raise EconomyError("state_cache")
        payload=reduce_payload(known[url],v["payload"])
        if encode(payload)!=encode(v["payload"]):
            raise EconomyError("state_cache")
        cache[url]=(payload,v["etag"],v["expires"],v["validated"])
    for when in state["nextAttempt"].values():
        if not integer(when,1,now+MIN_REFRESH):
            raise EconomyError("state_cooldown")
    backend.cache=cache
    backend.next_attempt=dict(state["nextAttempt"])
    backend.blocked=state["blocked"]


def refresh(directory,league_id,league_name,agent,*,enabled=False,fetch=None,clock=time.time):
    """One bounded attempt. State and last good snapshot survive process restart.

    A malformed or wrong-league state blocks access rather than silently
    discarding cooldowns. A 429 latches until the operator reviews the cause.
    Backend host must serialize invocations and preserve its state directory.
    """
    if not text(league_id,80) or not text(league_name,80):
        raise EconomyError("league_scope")
    kwargs={"backend_enabled":enabled,"clock":clock}
    if fetch is not None:
        kwargs["fetch"]=fetch
    backend=Backend(agent,**kwargs)
    directory=Path(directory)
    directory.mkdir(parents=True,exist_ok=True)
    if directory.is_symlink():
        raise EconomyError("state_directory")
    state=directory/STATE
    if state.exists() or state.is_symlink():
        restore(backend,load_file(state,STATE_LIMIT),league_id,league_name,int(clock()))
    # Checkpoint request intent BEFORE every network request. If the host
    # persists this directory, an interrupted request retains its cooldown.
    upstream=backend.fetch
    def checkpointed(url,identity,etag):
        atomic(state,state_for(backend,league_id,league_name),STATE_LIMIT)
        return upstream(url,identity,etag)
    backend.fetch=checkpointed
    try:
        result=backend.collect(league_id,league_name)
    finally:
        atomic(state,state_for(backend,league_id,league_name),STATE_LIMIT)
    atomic(directory/SNAPSHOT,result,MAX_OUTPUT)
    return {"status":"published_local_snapshot","items":len(result["items"]),
            "currencies":len(result["currency"]),"validatedAt":result["validatedAt"]}


def main():
    # No secrets on the command line or in logs. GitHub private backend host
    # supplies these variables; the desktop must never invoke this entrypoint.
    try:
        if os.getenv("POB_ECONOMY_BACKEND_ENABLED")!="1":
            raise EconomyError("backend_unconfigured")
        result=refresh(Path(os.environ["POB_ECONOMY_STATE_DIR"]),
                       os.environ["POB_ECONOMY_LEAGUE_ID"],
                       os.environ["POB_ECONOMY_LEAGUE"],
                       os.environ["POB_ECONOMY_AGENT"],enabled=True)
        print(json.dumps(result))
        return 0
    except Exception:
        print('{"status":"unavailable","reason":"backend_refresh_failed"}')
        return 1


if __name__=="__main__":
    raise SystemExit(main())
