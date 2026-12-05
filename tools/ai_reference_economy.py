"""Public poe.ninja economy overview producer for a separately approved backend.

Documented public endpoints only: https://poe.ninja/docs/api
No character/build APIs, trade listings, account tokens, XML, or desktop network
requests. Backend deployment and descriptive app/contact identity are separate
operator decisions. Output is aggregate discovery evidence, not an appraisal.
"""
import json
import math
import re
import ssl
import time
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import (HTTPRedirectHandler, HTTPSHandler, ProxyHandler,
                            Request, build_opener)

SOURCE = "poe_ninja_economy"
HOST = "https://poe.ninja/poe1/api/economy"
CATEGORIES = ("UniqueWeapon", "UniqueArmour", "UniqueAccessory")
MIN_REFRESH = 900
MAX_BODY = 8 * 1024 * 1024
MAX_ROWS = 6000
MAX_OUTPUT = 2 * 1024 * 1024


class EconomyError(Exception):
    pass


def text(value, limit=160):
    return (type(value) is str and 0 < len(value) <= limit and value.strip() == value
            and not any(ord(c)<32 or ord(c)==127 or c in "^<>" for c in value))


def integer(value, low, high):
    return type(value) is int and low <= value <= high


def price(value):
    return (type(value) in (int,float) and 0 < value <= 10**12
            and math.isfinite(value))


def unique_keys(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise EconomyError("duplicate_key")
        out[key] = value
    return out


def invalid_constant(_):
    raise EconomyError("invalid_number")


def leagues(payload):
    if type(payload) is not list or len(payload)>100:
        raise EconomyError("league_schema")
    out, names = {}, set()
    for row in payload:
        if (type(row) is not dict or not text(row.get("id"),80)
                or not text(row.get("name"),80) or row["id"] in out
                or row["name"] in names):
            raise EconomyError("league_schema")
        out[row["id"]] = row["name"]
        names.add(row["name"])
    return out


def lines(payload, limit):
    if type(payload) is not dict or type(payload.get("lines")) is not list or len(payload["lines"])>limit:
        raise EconomyError("overview_schema")
    if any(type(row) is not dict for row in payload["lines"]):
        raise EconomyError("overview_schema")
    return payload["lines"]


def item_rows(category, payload):
    if category not in CATEGORIES:
        raise EconomyError("category")
    out, seen = [], set()
    for row in lines(payload,MAX_ROWS):
        # Only regular uniques; variants remain separate observations.
        # Missing sample or price metadata never becomes a price.
        if row.get("itemClass") != 3 or type(row.get("itemClass")) is not int:
            continue
        if (not text(row.get("name")) or not text(row.get("baseType"))
                or not price(row.get("chaosValue"))
                or not integer(row.get("count"),3,10**7)
                or not integer(row.get("listingCount"),3,10**7)
                or not integer(row.get("id"),1,10**12)):
            continue
        key = row["id"]
        if key in seen:
            raise EconomyError("duplicate_item")
        seen.add(key)
        corrupted = row.get("corrupted")
        corruption = int(corrupted) if type(corrupted) is bool else -1
        links = row.get("links",0)
        if not integer(links,0,6):
            continue
        variant = row.get("variant") or ""
        if variant and not text(variant,160):
            continue
        out.append({"id":key,"category":category,"name":row["name"],
                    "base":row["baseType"],"corruption":corruption,"links":links,
                    "variant":variant,"chaos":row["chaosValue"],
                    "count":row["count"],"listingCount":row["listingCount"]})
    return out


def currency_rows(payload):
    wanted = {"Divine Orb":"divine","Mirror of Kalandra":"mirror"}
    out = {}
    for row in lines(payload,3000):
        name = wanted.get(row.get("currencyTypeName")) if type(row.get("currencyTypeName")) is str else None
        if name is None or not price(row.get("chaosEquivalent")):
            continue
        if name in out:
            raise EconomyError("duplicate_currency")
        out[name] = row["chaosEquivalent"]
    return out


def snapshot(league_id, league_name, validated_at, categories, currency):
    if (not text(league_id,80) or not text(league_name,80)
            or not integer(validated_at,1,10**12) or set(categories)!=set(CATEGORIES)):
        raise EconomyError("snapshot_scope")
    items = []
    for cat in CATEGORIES:
        items.extend(item_rows(cat,categories[cat]))
    if len(items)>MAX_ROWS:
        raise EconomyError("snapshot_limit")
    result = {"version":1,"source":SOURCE,"leagueId":league_id,"league":league_name,
              "validatedAt":validated_at,"realm":"unverified","patch":"unverified",
              "items":items,"currency":currency_rows(currency)}
    encoded = json.dumps(result,ensure_ascii=True,allow_nan=False,separators=(",",":")).encode()
    if len(encoded)>MAX_OUTPUT:
        raise EconomyError("snapshot_limit")
    return result


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs):
        return None


def http_get(url,agent,etag):
    headers = {"User-Agent":agent,"Accept":"application/json","Accept-Encoding":"identity"}
    if etag:
        headers["If-None-Match"] = etag
    opener = build_opener(ProxyHandler({}),NoRedirect(),HTTPSHandler(context=ssl.create_default_context()))
    try:
        with opener.open(Request(url,headers=headers,method="GET"),timeout=15) as response:
            if response.status!=200 or response.geturl()!=url or response.headers.get_content_type()!="application/json":
                raise EconomyError("source_response")
            length=response.headers.get("Content-Length")
            if length is not None and (not length.isdecimal() or int(length)>MAX_BODY):
                raise EconomyError("body_limit")
            chunks,size,deadline=[],0,time.monotonic()+30
            while True:
                if time.monotonic()>deadline:
                    raise EconomyError("timeout")
                chunk=response.read1(min(65536,MAX_BODY+1-size))
                if not chunk:
                    break
                size+=len(chunk)
                if size>MAX_BODY:
                    raise EconomyError("body_limit")
                chunks.append(chunk)
            return 200,dict(response.headers.items()),json.loads(
                b"".join(chunks).decode("utf-8"),object_pairs_hook=unique_keys,parse_constant=invalid_constant)
    except HTTPError as exc:
        status,headers=exc.code,dict(exc.headers.items())
        exc.close()
        return status,headers,None
    except Exception:
        raise EconomyError("source_unavailable") from None


def header(headers,name):
    return next((v for k,v in headers.items() if k.lower()==name),"")


def refresh_delay(headers):
    control=header(headers,"cache-control")
    matches=re.findall(r"(?:^|,)\s*(?:s-maxage|max-age)\s*=\s*(\d+)",control,re.I)
    # Conservative longer interval; never shorten an upstream cache lifetime.
    return max([MIN_REFRESH]+[int(v) for v in matches])


class Backend:
    """Single sequential backend instance; deploy only after operator approval.
    No automatic retry, cache bypass, client-controlled endpoints or raw user data.
    Caller must reuse this instance (shared process cache across requests).
    """
    def __init__(self,agent,*,backend_enabled=False,fetch=http_get,clock=time.time):
        if (backend_enabled is not True or not text(agent,200)
                or not re.fullmatch(r"[A-Za-z0-9_.-]{1,80}/[A-Za-z0-9_.-]{1,32} \(contact: [A-Za-z0-9_.+@-]{3,80}\)",agent)):
            raise EconomyError("backend_unconfigured")
        self.agent,self.fetch,self.clock=agent,fetch,clock
        self.cache={}
        self.next_attempt={}
        self.blocked=False
        self.selected=None

    def _get(self,path,params=None):
        if path=="/leagues":
            if params is not None:
                raise EconomyError("endpoint")
        elif path in ("/stash/current/item/overview","/stash/current/currency/overview"):
            if (self.selected is None or type(params) is not dict or set(params)!={"league","type"}
                    or params["league"]!=self.selected[0]
                    or (path.endswith("/item/overview") and params["type"] not in CATEGORIES)
                    or (path.endswith("/currency/overview") and params["type"]!="Currency")):
                raise EconomyError("endpoint")
        else:
            raise EconomyError("endpoint")
        url=HOST+path+("?" + urlencode(params) if params else "")
        now=int(self.clock())
        previous=self.cache.get(url)
        if self.blocked:
            raise EconomyError("rate_limited")
        if previous and now<previous[2]:
            return previous[0],previous[3]
        if now<self.next_attempt.get(url,0):
            raise EconomyError("request_cooldown")
        self.next_attempt[url]=now+MIN_REFRESH
        status,headers,payload=self.fetch(url,self.agent,previous[1] if previous else None)
        if status==429:
            self.blocked=True
            raise EconomyError("rate_limited")
        if status==304 and previous:
            payload=previous[0]
        elif status!=200:
            raise EconomyError("source_unavailable")
        # No-store forbids retaining the response; decline it instead of
        # publishing a cache-dependent result. No cache-busting requests.
        control=header(headers,"cache-control").lower()
        if "no-store" in control or "private" in control:
            raise EconomyError("cache_policy")
        etag=header(headers,"etag") or (previous[1] if status==304 and previous else "")
        if not isinstance(etag,str) or len(etag)>256 or any(ord(c)<32 for c in etag):
            raise EconomyError("etag")
        delay=refresh_delay(headers)
        self.cache[url]=(payload,etag,now+delay,now)
        return payload,now

    def collect(self,league_id,league_name):
        if not text(league_id,80) or not text(league_name,80):
            raise EconomyError("league_scope")
        if self.selected is not None and self.selected!=(league_id,league_name):
            raise EconomyError("single_league_backend")
        catalog,_=self._get("/leagues")
        if leagues(catalog).get(league_id)!=league_name:
            raise EconomyError("league_scope")
        self.selected=(league_id,league_name)
        categories,times={},[]
        for category in CATEGORIES:
            data,at=self._get("/stash/current/item/overview",{"league":league_id,"type":category})
            categories[category]=data;times.append(at)
        data,at=self._get("/stash/current/currency/overview",{"league":league_id,"type":"Currency"})
        times.append(at)
        if int(self.clock())-min(times)>1800:
            raise EconomyError("stale_snapshot")
        return snapshot(league_id,league_name,min(times),categories,data)
