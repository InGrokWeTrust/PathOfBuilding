"""Session-local reference calculation channel. Never uses the GitHub mailbox."""
import hashlib
import json
import os
from pathlib import Path
import re
import tempfile
import threading

from ai_reference_probe import MAX_REPORT, ProbeError, git, probe, read_xml, validate_report
import subprocess
from ai_reference_currency_session import CurrencySession, AGENT_ENV, PERMISSION_ENV, READY_ENV
from ai_reference_cache import CalculationCache, ENGINE_ENV
from ai_reference_validation import collect as collect_validation
from ai_reference_economy_mirror import EconomyMirror, ENABLED_ENV, REPO_ENV

MAX_JOBS = 128


def receipt(job, path, commit, calculate=probe):
    """Bind the receipt to the exact local input; no path or XML in the result."""
    failure = {"version": 1, "job": job, "status": "failed"}
    try:
        raw = read_xml(path)
        result = calculate(path, commit)
        if not isinstance(result, dict):
            return failure
        if result.get("status") == "probe_failed":
            fields = {"version", "status", "phase", "line", "module"} & result.keys()
            diagnostic = validate_report({key: result[key] for key in fields})
            if (result.get("sourceCommit") == commit and result.get("inputBytes") == len(raw)
                    and result.get("inputSHA256") == hashlib.sha256(raw).hexdigest()
                    and result.get("authoritativeTargets") is False and read_xml(path) == raw):
                return {**failure, "phase": diagnostic["phase"], "line": diagnostic["line"],
                        **({"module": diagnostic["module"]} if "module" in diagnostic else {})}
            return failure
        if result.get("status") != "probe_ok":
            return failure
        if (result.get("sourceCommit") != commit or result.get("inputBytes") != len(raw)
                or result.get("inputSHA256") != hashlib.sha256(raw).hexdigest()
                or result.get("authoritativeTargets") is not False
                or read_xml(path) != raw):
            return failure
        fields = {"version", "status", "mode", "level", "metrics", "context", "resources", "mechanics", "dependencies"}
        if not fields.issubset(result):
            raise ProbeError("report_schema")
        report = validate_report({key: result[key] for key in fields})
        return {**report, "job": job, "sourceCommit": commit,
                "inputBytes": len(raw), "inputSHA256": result["inputSHA256"],
                "authoritativeTargets": False}
    except ProbeError as exc:
        codes = {"source_dirty", "source_commit", "source_changed", "scratch_space", "worker_failed",
                 "report_schema", "archive_limit", "reference_input", "runtime_missing", "reference_path", "jewel_data"}
        code = str(exc)
        known_exit = re.fullmatch(r"worker_exit_(starting|dll|lua|close|report)_[0-9a-f]{8}", code)
        return {**failure, "phase": code if code in codes or known_exit else "host_unavailable", "line": 0}
    except subprocess.TimeoutExpired:
        return {**failure, "phase": "timeout", "line": 0}
    except Exception:
        return failure


class ReferenceSession:
    """At most one sequential job at a time; a dedicated thread does not delay
    normal mailbox polling. On normal close finish bounded work before updating.
    """
    def __init__(self, root, checkout):
        self.root = Path(root)
        self.checkout = Path(checkout)
        self.temp = None
        self.directory = None
        self.commit = None
        self.thread = None
        self.currency = None
        self.cache = None
        self.economy = None
        self.stop = threading.Event()
        self.validation_collected = False

    def __enter__(self):
        try:
            commit = git(self.checkout, "rev-parse", "HEAD").decode("ascii").strip()
            if not re.fullmatch(r"[0-9a-f]{40}", commit):
                return self
            self.temp = tempfile.TemporaryDirectory(prefix="reference-session-", dir=self.root)
            self.directory = Path(self.temp.name)
            self.commit = commit
            try:
                self.cache = CalculationCache(self.root,self.checkout,commit)
            except Exception:
                self.cache = None  # cache failure never blocks fresh native calculation
            self.thread = threading.Thread(target=self.run, name="reference-calculator", daemon=False)
            self.thread.start()
            # Independent optional worker: missing permission cannot break the native calculator.
            try:
                self.currency = CurrencySession(self.directory, self.commit)
                self.currency.start()
            except Exception:
                if self.currency is not None:
                    self.currency.close()
                self.currency = None
            try:
                self.economy = EconomyMirror(self.root)
                self.economy.start()
            except Exception:
                if self.economy is not None:
                    self.economy.close()
                self.economy = None
        except Exception:
            self.close()
        return self

    def environment(self):
        env = dict(os.environ)
        for name in ("POB_AI_REFERENCE_DIR", "POB_AI_REFERENCE_COMMIT", AGENT_ENV, PERMISSION_ENV, READY_ENV, ENGINE_ENV, ENABLED_ENV, REPO_ENV):
            env.pop(name, None)
        if self.directory is not None and self.commit:
            env["POB_AI_REFERENCE_DIR"] = self.directory.as_posix()
            env["POB_AI_REFERENCE_COMMIT"] = self.commit
            if self.cache is not None:
                env[ENGINE_ENV] = self.cache.engine
            if self.currency is not None and self.currency.ready:
                env[READY_ENV] = "1"
        return env

    def collect_validation(self):
        if not self.validation_collected and self.directory is not None and self.commit:
            try:
                self.validation_collected=collect_validation(self.directory,self.root,self.commit)
            except Exception:
                pass  # Reporting never blocks native jobs or normal mailbox polling.

    def run(self):
        for job in range(1, MAX_JOBS + 1):
            path = self.directory / f"job-{job}.xml"
            while not self.stop.is_set() and not path.is_file():
                self.collect_validation()
                self.stop.wait(0.25)
            if self.stop.is_set():
                return
            result = (self.cache.calculate(job,path,self.commit,receipt)
                      if self.cache is not None else receipt(job,path,self.commit))
            try:
                encoded = json.dumps(result, allow_nan=False, separators=(",", ":"))
                if len(encoded.encode("utf-8")) > MAX_REPORT:
                    raise ValueError("receipt_size")
                draft = self.directory / f"result-{job}.tmp"
                final = self.directory / f"result-{job}.json"
                with draft.open("x", encoding="utf-8") as handle:
                    handle.write(encoded)
                if final.exists():
                    raise ValueError("duplicate_receipt")
                draft.rename(final)
                path.unlink()
            except (OSError, ValueError):
                return
        # At the bounded job ceiling, permit the terminal report to arrive.
        while not self.stop.is_set() and not self.validation_collected:
            self.collect_validation()
            self.stop.wait(0.25)

    def close(self):
        self.stop.set()
        if self.economy is not None:
            self.economy.close()
        self.economy = None
        if self.currency is not None:
            self.currency.close()
            self.currency = None
        if self.thread is not None and self.thread.is_alive():
            self.thread.join()
        self.thread = None
        self.collect_validation()
        self.directory = None
        self.commit = None
        self.cache = None
        if self.temp is not None:
            try:
                self.temp.cleanup()
            except OSError:
                pass
            self.temp = None

    def __exit__(self, *_):
        self.close()
