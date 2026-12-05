"""Private, one-shot currency channel for the native reference UI.

The local operator must already have an application identity and permission
from GGG for this use. Configuration does not establish that permission.
There is no default identity or automatic query. The private session directory
is a cooperative local trust boundary, not protection against local malware.
"""
import json
import os
from pathlib import Path
import threading
import time

from ai_reference_currency import (CurrencyCollector, SourceError, SOURCE,
                                   _scope, _unique_keys, _bad_constant)

MAX_JOBS = 24
MAX_REQUEST = 4096
MAX_RESULT = 16384
MAX_AGE = 60
AGENT_ENV = "POB_AI_CURRENCY_USER_AGENT"
PERMISSION_ENV = "POB_AI_CURRENCY_PROVIDER_APPROVED"
READY_ENV = "POB_AI_CURRENCY_READY"


def request(raw, job, commit, now):
    if not isinstance(raw, bytes) or not 0 < len(raw) <= MAX_REQUEST:
        raise SourceError("request_invalid")
    try:
        value = json.loads(raw.decode("utf-8"), object_pairs_hook=_unique_keys,
                           parse_constant=_bad_constant)
    except (ValueError, UnicodeError, RecursionError, SourceError):
        raise SourceError("request_invalid") from None
    if (type(value) is not dict or set(value) !=
            {"version", "job", "scope", "source", "approvedAt", "hour", "intent"}
            or type(value["version"]) is not int or value["version"] != 1
            or type(value["job"]) is not int or value["job"] != job
            or not 1 <= job <= MAX_JOBS or value["source"] != SOURCE
            or value["intent"] != "user_confirmed_one_public_currency_request"
            or type(now) is not int or type(value["approvedAt"]) is not int
            or not 0 <= now - value["approvedAt"] <= MAX_AGE
            or type(value["hour"]) is not int or value["hour"] < 3600
            or value["hour"] != now // 3600 * 3600 - 3600
            or value["approvedAt"] // 3600 != now // 3600):
        raise SourceError("request_invalid")
    return _scope(value["scope"], commit), value["hour"]


def process(raw, job, commit, collector, *, clock=time.time):
    failure = {"version": 1, "job": job, "status": "failed"}
    try:
        scope, hour = request(raw, job, commit, int(clock()))
        if collector is None:
            return {**failure, "reason": "provider_unconfigured"}
        # Consent is the exact, fresh request from the trusted native
        # confirmation callback. Never derive consent from a result or XML.
        grant = collector.approve(scope, lambda v: v["scope"] == scope
                                  and v["hour"] == hour
                                  and v["source"] == SOURCE
                                  and v["networkLimit"] == 1
                                  and v["noItemsOrAccountData"] is True)
        if request(raw, job, commit, int(clock())) != (scope, hour):
            raise SourceError("request_invalid")
        result = collector.collect(grant, scope)
        if result.get("scope") != scope or result.get("hour") != hour:
            raise SourceError("receipt_invalid")
        return {"version": 1, "job": job, "status": "returned", "receipt": result}
    except SourceError as exc:
        code = str(exc)
        allowed = {"request_invalid", "scope_invalid", "scope_changed", "approval_declined",
                   "approval_required", "approval_expired", "source_blocked", "receipt_invalid"}
        return {**failure, "reason": code if code in allowed else "provider_unavailable"}
    except Exception:
        return {**failure, "reason": "provider_unavailable"}


class CurrencySession:
    def __init__(self, directory, commit, *, environ=None, factory=CurrencyCollector):
        self.directory = Path(directory)
        self.commit = commit
        self.stop = threading.Event()
        self.thread = None
        self.collector = None
        env = os.environ if environ is None else environ
        if env.get(PERMISSION_ENV) == "1":
            try:
                self.collector = factory(commit, env.get(AGENT_ENV, ""))
            except Exception:
                pass

    @property
    def ready(self):
        return self.collector is not None and self.thread is not None and self.thread.is_alive()

    def start(self):
        if self.collector is not None and self.thread is None:
            self.thread = threading.Thread(target=self.run, name="reference-currency", daemon=False)
            self.thread.start()

    def run(self):
        for job in range(1, MAX_JOBS + 1):
            path = self.directory / f"currency-{job}.json"
            while not self.stop.is_set() and not path.exists():
                self.stop.wait(0.25)
            if self.stop.is_set():
                return
            try:
                if path.is_symlink() or not path.is_file():
                    return
                with path.open("rb") as handle:
                    raw = handle.read(MAX_REQUEST + 1)
                path.unlink()  # consume before processing; no replay/retry
                if self.stop.is_set():
                    return
                result = process(raw, job, self.commit, self.collector)
                data = json.dumps(result, allow_nan=False, separators=(",", ":")).encode("utf-8")
                if len(data) > MAX_RESULT:
                    return
                draft = self.directory / f"currency-result-{job}.tmp"
                final = self.directory / f"currency-result-{job}.json"
                if final.exists() or final.is_symlink():
                    return
                with draft.open("xb") as handle:
                    handle.write(data)
                draft.rename(final)
            except (OSError, ValueError):
                return

    def close(self):
        self.stop.set()
        if self.thread is not None and self.thread.is_alive():
            self.thread.join()
        self.thread = None
        self.collector = None
