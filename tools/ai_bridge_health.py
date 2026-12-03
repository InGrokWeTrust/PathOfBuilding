"""Bounded opt-in health telemetry for the private PoB exchange."""
import base64
import json
import os
import re
import subprocess
import time

from ai_trade_mailbox import ID, REPO, MAX_REQUEST, api, read_local, verify_private

HEALTH_PATH = "health/status.json"
HEARTBEAT_SECONDS = 300

# Never transmit raw logs, exception messages, paths or arbitrary status text.
POB_STATES = (
    ("Waiting: trade calculation busy", "trade_busy"),
    ("Waiting: local analysis opt-in missing", "opt_in_missing"),
    ("Waiting: request missing or unreadable", "request_missing"),
    ("Rejected: request size", "request_size"),
    ("Waiting: request is not a valid offline analysis", "request_invalid"),
    ("Rejected: unexpected request field", "request_invalid"),
    ("Rejected: invalid passive request", "request_invalid"),
    ("Rejected: invalid gem request", "request_invalid"),
    ("Rejected: invalid reservation request", "request_invalid"),
    ("Rejected: invalid budget request", "request_invalid"),
    ("Rejected: invalid progression request", "request_invalid"),
    ("Rejected: invalid assessment request", "request_invalid"),
    ("Rejected: invalid manual trade plan", "request_invalid"),
    ("Rejected: invalid local manual evidence", "request_invalid"),
    ("Waiting: local manual approval and evidence", "awaiting_manual_approval"),
    ("Waiting: build calculations not ready", "build_not_ready"),
    ("Calculating:", "calculating"),
    ("Calculation error:", "calculation_error"),
    ("Encoding error:", "encoding_error"),
    ("Unable to open temporary result file", "file_open_error"),
    ("Unable to rename result:", "file_rename_error"),
    ("Unable to write or close result file", "file_write_error"),
    ("Published locally:", "published"),
    ("Result exists:", "result_exists"),
)

MAILBOX_STATES = (
    ("No request in private mailbox.", "idle"),
    ("Returned result ", "returned"),
    ("Request ", "request_status"),
    ("Offline analysis paused.", "opt_in_missing"),
    ("Offline analysis ready.", "awaiting_pob"),
    ("New offline analysis staged.", "staged"),
    ("New request staged.", "awaiting_manual_trade"),
    ("Manual trade plan awaiting local approval and evidence.", "awaiting_manual_approval"),
    ("A different local request is still outstanding", "request_conflict"),
)


def version_at_start(pob_root):
    try:
        result = subprocess.run(
            ["git", "rev-parse", "HEAD"], cwd=str(pob_root),
            capture_output=True, text=True, timeout=5,
            creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0,
        )
        sha = result.stdout.strip()
        if result.returncode == 0 and re.fullmatch(r"[0-9a-f]{40}", sha):
            return sha
    except (OSError, subprocess.SubprocessError):
        pass
    return None


def mailbox_state(message):
    if message.startswith("Request ") and message.endswith(" already returned."):
        return "returned"
    if message.startswith("Request ready."):
        return "awaiting_manual_trade"
    return next((code for prefix, code in MAILBOX_STATES if message.startswith(prefix)), "unknown")


def error_state(exc):
    # Use fixed codes, not raw exception messages.
    if str(exc) == "GitHub request timed out.":
        return "network_timeout"
    if str(exc) == "GitHub request failed; check local gh login and repository access.":
        return "github_access_error"
    if str(exc) == "Refusing to exchange data: repository is not private.":
        return "privacy_blocked"
    return "bridge_error"


def snapshot(root, commit, state, failures):
    result = {
        "version": 1, "runningCommit": commit, "mailboxState": state,
        "consecutiveFailures": min(failures, 1000000),
        "pobState": "unavailable", "requestId": None,
        "localResultExists": False, "requestAgeSeconds": None,
        "analysisPollAgeSeconds": None, "analysisPollFreshness": "unknown",
    }
    request_path = root / "request.json"
    try:
        job = read_local(request_path, MAX_REQUEST)
        rid = job.get("id") if isinstance(job, dict) else None
        if not isinstance(rid, str) or not ID.fullmatch(rid):
            return result
        result["requestId"] = rid
        result["localResultExists"] = (root / ("result-" + rid + ".json")).is_file()
        request_mtime = request_path.stat().st_mtime
        result["requestAgeSeconds"] = min(max(0, int(time.time() - request_mtime)), 31536000)
        status_path = root / "analysis-status.txt"
        if job.get("kind") not in {"analysis", "combination", "passive", "gem", "reservation", "budget", "progression", "trade_search", "assessment"}:
            result["pobState"] = "manual_trade"
        else:
            status_mtime = status_path.stat().st_mtime
            age = min(max(0, int(time.time() - status_mtime)), 31536000)
            result["analysisPollAgeSeconds"] = age
            result["analysisPollFreshness"] = "recent" if age <= 45 else "delayed"
            if status_mtime < request_mtime:
                result["pobState"] = "stale"
                return result
            with status_path.open("rb") as stream:
                raw = stream.read(1025)
            if len(raw) > 1024:
                return result
            line = raw.decode("utf-8", errors="replace").strip()
            # Lua writes a timestamp followed by a fixed status prefix.
            message = line[20:] if re.match(r"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} ", line) else ""
            result["pobState"] = next((code for prefix, code in POB_STATES if message.startswith(prefix)), "unknown")
    except (OSError, ValueError, RuntimeError):
        pass
    except Exception:
        # Health reporting must never interfere with the actual mailbox.
        pass
    return result


class HealthReporter:
    def __init__(self, root, pob_root):
        self.root = root
        self.pob_root = pob_root
        self.commit = version_at_start(pob_root)
        self.last_signature = None
        self.last_sent = None

    def publish(self, state, failures=0, force=False, update_state=None):
        if not (self.root / "auto-analysis.enabled").is_file():
            return
        report = snapshot(self.root, self.commit, state, failures)
        report["autoUpdateEnabled"] = (self.root / "auto-update.enabled").is_file()
        if update_state is not None:
            report["updateState"] = update_state
            report["installedCommit"] = version_at_start(self.pob_root)
        signature = {k: v for k, v in report.items() if k not in ("requestAgeSeconds", "analysisPollAgeSeconds")}
        now = time.monotonic()
        if not force and signature == self.last_signature and self.last_sent is not None and now - self.last_sent < HEARTBEAT_SECONDS:
            return
        report["observedAt"] = int(time.time())
        branch = verify_private()
        path = "repos/" + REPO + "/contents/" + HEALTH_PATH
        existing = api(path + "?ref=" + branch, missing_ok=True)
        if existing is not None and (existing.get("type") != "file" or not re.fullmatch(r"[0-9a-f]{40}", existing.get("sha", ""))):
            raise ValueError("Unexpected health file format.")
        payload = {
            "message": "Update PoB bridge health",
            "content": base64.b64encode(json.dumps(report, allow_nan=False).encode("utf-8")).decode("ascii"),
            "branch": branch,
        }
        if existing is not None:
            payload["sha"] = existing["sha"]
        if verify_private() != branch:
            raise ValueError("Mailbox branch changed.")
        api(path, "PUT", payload)
        self.last_signature, self.last_sent = signature, now
