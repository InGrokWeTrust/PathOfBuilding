"""Bounded public GGG historical currency adapter, separate from manual trade.

No automatic startup, account token, XML, item query, mailbox or game actions.
The local host must supply an authorised application identity and call approve
from an explicit user interaction. Nothing in a receipt can authorise network
access. This module is not yet registered as a production UI provider.
"""
import json
import re
import ssl
import time
from urllib.error import HTTPError, URLError
from urllib.request import (HTTPRedirectHandler, HTTPSHandler, ProxyHandler,
                            Request, build_opener)

SOURCE = "ggg_currency_exchange"
HOST = "https://web.poecdn.com/api/currency-exchange"
IDS = {"chaos": "Metadata/Items/Currency/CurrencyRerollRare",
       "divine": "Metadata/Items/Currency/CurrencyModValues",
       "mirror": "Metadata/Items/Currency/CurrencyDuplicate"}
SCOPE_FIELDS = {"sourceCommit", "inputSHA256", "referenceInputSHA256",
                "league", "realm", "patch", "treeVersion"}
MAX_BODY = 8 * 1024 * 1024
MAX_MARKETS = 20000
APPROVAL_SECONDS = 120


class SourceError(Exception):
    """Bounded, non-sensitive failure code."""


def _hex(value, n):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{%d}" % n, value)


def _text(value, limit):
    return (isinstance(value, str) and 0 < len(value) <= limit
            and value == value.strip()
            and not any(ord(c) < 32 or ord(c) == 127 or c in "^<>" for c in value))


def _scope(value, commit):
    if (type(value) is not dict or set(value) != SCOPE_FIELDS
            or not _hex(commit, 40) or value["sourceCommit"] != commit
            or not _hex(value["inputSHA256"], 64)
            or not _hex(value["referenceInputSHA256"], 64)
            or not _text(value["league"], 80)
            or value["realm"] not in ("pc", "xbox", "sony")
            or not _text(value["patch"], 16)
            or not re.fullmatch(r"3\.\d+\.\d+[a-zA-Z]?", value["patch"])
            or not _text(value["treeVersion"], 32)
            or not re.fullmatch(r"3_\d+", value["treeVersion"])):
        raise SourceError("scope_invalid")
    return dict(value)


def _agent(value):
    # Local configuration must represent an actually permitted application.
    # Syntax alone cannot establish GGG permission; never borrow PoB credentials.
    if (not isinstance(value, str) or len(value) > 200
            or not re.fullmatch(r"OAuth [A-Za-z0-9_.-]{1,80}/[A-Za-z0-9_.-]{1,32} \(contact: [A-Za-z0-9_.+@-]{3,80}\)", value)):
        raise SourceError("provider_unconfigured")
    return value


def _hour(now):
    if type(now) is not int or not 7200 <= now <= 10**12:
        raise SourceError("clock_invalid")
    return now // 3600 * 3600


def _url(realm, hour):
    if realm not in ("pc", "xbox", "sony") or type(hour) is not int or hour < 3600 or hour % 3600:
        raise SourceError("scope_invalid")
    return HOST + ("" if realm == "pc" else "/" + realm) + "/" + str(hour)


def _unique_keys(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise SourceError("invalid_response")
        out[key] = value
    return out


def _bad_constant(_):
    raise SourceError("invalid_response")


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def _fetch_json(url, agent):
    # Only called by a granted collector; no account cookies, proxy or redirect.
    opener = build_opener(ProxyHandler({}), _NoRedirect(),
                          HTTPSHandler(context=ssl.create_default_context()))
    request = Request(url, headers={"User-Agent": agent,
                                   "Accept": "application/json",
                                   "Accept-Encoding": "identity"}, method="GET")
    try:
        deadline = time.monotonic() + 20
        with opener.open(request, timeout=10) as response:
            if response.status != 200 or response.geturl() != url:
                raise SourceError("source_unavailable")
            if response.headers.get_content_type() != "application/json":
                raise SourceError("invalid_response")
            length = response.headers.get("Content-Length")
            if length is not None and (not length.isdecimal() or int(length) > MAX_BODY):
                raise SourceError("invalid_response")
            chunks, size = [], 0
            while True:
                if time.monotonic() > deadline:
                    raise SourceError("source_unavailable")
                chunk = response.read1(min(65536, MAX_BODY + 1 - size))
                if not chunk:
                    break
                size += len(chunk)
                if size > MAX_BODY:
                    raise SourceError("invalid_response")
                chunks.append(chunk)
            return json.loads(b"".join(chunks).decode("utf-8"),
                              object_pairs_hook=_unique_keys, parse_constant=_bad_constant)
    except HTTPError as exc:
        # Do not retry, and don't disclose URLs, headers or response bodies.
        code = exc.code
        exc.close()
        raise SourceError("rate_limited" if code == 429 else "source_unavailable") from None
    except (URLError, OSError, TimeoutError):
        raise SourceError("source_unavailable") from None
    except (ValueError, UnicodeError, RecursionError):
        raise SourceError("invalid_response") from None


def _rates(scope, hour, response):
    if (type(response) is not dict or type(response.get("next_change_id")) is not int
            or type(response.get("markets")) is not list
            or len(response["markets"]) > MAX_MARKETS):
        raise SourceError("invalid_response")
    nxt = response["next_change_id"]
    if nxt == hour:
        # GGG says wait until the next hourly boundary.
        if response["markets"]:
            raise SourceError("invalid_response")
        return "end_of_stream", []
    if nxt != hour + 3600:
        raise SourceError("invalid_response")
    result = {}
    for market in response["markets"]:
        if type(market) is not dict:
            raise SourceError("invalid_response")
        if market.get("league") != scope["league"]:
            continue
        pair = market.get("market_pair")
        if type(pair) is not list or len(pair) != 2 or not all(isinstance(x, str) for x in pair):
            raise SourceError("invalid_response")
        for currency in ("divine", "mirror"):
            a, b = IDS[currency], IDS["chaos"]
            if pair != [a, b] and pair != [b, a]:
                continue
            if currency in result or market.get("market_id") != "|".join(pair):
                raise SourceError("invalid_response")
            volume = market.get("volume_traded")
            if type(volume) is not dict:
                raise SourceError("invalid_response")
            x, y = volume.get(a), volume.get(b)
            if (type(x) is not int or type(y) is not int
                    or not 1 <= x <= 10**12 or not 1 <= y <= 10**12):
                raise SourceError("invalid_response")
            result[currency] = {"source": SOURCE, "kind": "historical_volume_ratio",
                                "from": currency, "to": "chaos", "observedAt": nxt,
                                "baseVolume": x, "quoteVolume": y,
                                "league": scope["league"], "realm": scope["realm"],
                                "patch": scope["patch"]}
    rows = [result[c] for c in ("divine", "mirror") if c in result]
    return ("observed" if rows else "no_matching_market"), rows


class CurrencyCollector:
    """One local, single-threaded session; no persisted permission or cache.

    approve() must be called by a trusted local interactive host. A market
    receipt is never consent. A grant is an opaque in-memory object, one-use
    and scope-bound. Provider identity and allowed use must be established
    separately before construction. Patch is a selected scope label; the
    historical feed does not independently identify the patch.
    """
    def __init__(self, commit, user_agent, *, fetch=_fetch_json, clock=time.time):
        if not _hex(commit, 40):
            raise SourceError("scope_invalid")
        self.commit = commit
        self.agent = _agent(user_agent)
        self.fetch = fetch
        self.clock = clock
        self.pending = None
        self.attempt_hour = None
        self.cache = None
        self.blocked = False

    def approve(self, scope, confirm):
        scoped = _scope(scope, self.commit)
        self.pending = None
        if self.blocked:
            raise SourceError("source_blocked")
        now = int(self.clock())
        hour = _hour(now) - 3600
        # A bounded timestamp-code probe of the last completed hour. Failure
        # must not trigger a historical backfill or alternative endpoint.
        view = {"source": SOURCE, "scope": dict(scoped), "url": _url(scoped["realm"], hour),
                "hour": hour, "networkLimit": 1, "noItemsOrAccountData": True}
        if confirm(view) is not True:
            raise SourceError("approval_declined")
        if _scope(scope, self.commit) != scoped:
            raise SourceError("scope_changed")
        after = int(self.clock())
        if after < now or after - now >= APPROVAL_SECONDS or _hour(after) != hour + 3600:
            raise SourceError("approval_expired")
        token = object()
        self.pending = (token, scoped, after, hour)
        return token

    def collect(self, token, scope):
        pending, self.pending = self.pending, None
        if pending is None or token is not pending[0]:
            raise SourceError("approval_required")
        _, scoped, issued, hour = pending
        now = int(self.clock())
        if _scope(scope, self.commit) != scoped:
            raise SourceError("scope_changed")
        if now < issued or now - issued >= APPROVAL_SECONDS or _hour(now) != hour + 3600:
            raise SourceError("approval_expired")
        if self.blocked:
            raise SourceError("source_blocked")
        key = (scoped["realm"], hour)
        base = {"version": 1, "scope": scoped, "hour": hour, "source": SOURCE, "rates": []}
        if self.cache is not None and self.cache[0] == key:
            response = self.cache[1]
        elif self.attempt_hour is not None and self.attempt_hour >= hour:
            return {**base, "status": "hour_limit"}
        else:
            self.attempt_hour = hour
            self.cache = None
            try:
                response = self.fetch(_url(scoped["realm"], hour), self.agent)
                # Check top-level identity before keeping even a private cache.
                status, rows = _rates(scoped, hour, response)
                self.cache = (key, response)
                return {**base, "status": status, "rates": rows}
            except SourceError as exc:
                code = str(exc)
                if code == "rate_limited":
                    self.blocked = True
                if code not in ("rate_limited", "source_unavailable", "invalid_response"):
                    code = "source_unavailable"
                return {**base, "status": code}
            except Exception:
                return {**base, "status": "source_unavailable"}
        try:
            status, rows = _rates(scoped, hour, response)
            return {**base, "status": status, "rates": rows}
        except SourceError:
            return {**base, "status": "invalid_response"}
