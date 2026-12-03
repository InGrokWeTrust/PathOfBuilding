"""Local one-use consent for a manual trade plan.

Offline only: no mailbox routing, API calls, purchases or character changes.
A receipt records consent to the exact manual plan; it does not grant API access.
The caller must supply a trusted local root and native current character level.
"""
import hashlib
import json
import os
from pathlib import Path
import time

from ai_trade_mailbox import BridgeError, MAX_REQUEST, read_local
from ai_trade_search import validate_trade_search_plan

APPROVAL_SECONDS = 300
RECEIPT_FIELDS = {"version", "id", "digest", "issuedAt", "expiresAt"}


def _snapshot(plan, league, approved_level, approved_budget, current_level):
    validate_trade_search_plan(plan, league, approved_level, approved_budget)
    if type(current_level) is not int or current_level != plan["expectedLevel"]:
        raise BridgeError("Current native character level does not match trade plan.")
    canonical = json.dumps(plan, sort_keys=True, separators=(",", ":"), allow_nan=False)
    return json.loads(canonical), hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def _directory(root):
    path = Path(root) / "trade-approvals"
    try:
        path.mkdir(mode=0o700, exist_ok=True)
        if path.is_symlink() or not path.is_dir():
            raise OSError("Invalid local approval directory.")
    except OSError:
        raise BridgeError("Local trade approval storage unavailable.") from None
    return path


def _paths(root, request_id):
    folder = _directory(root)
    return folder / (request_id + ".approved.json"), folder / (request_id + ".used.json")


def _write_once(path, record):
    # Exclusive creation makes the ID non-reusable even if a write is interrupted.
    # Never delete, replace or retry a partially written approval/consumption.
    try:
        with path.open("xb") as stream:
            stream.write(json.dumps(record, sort_keys=True, allow_nan=False).encode("utf-8"))
            stream.flush()
            os.fsync(stream.fileno())
    except FileExistsError:
        raise BridgeError("Trade approval ID already recorded; use a new request ID.") from None
    except OSError:
        raise BridgeError("Local trade approval write failed; do not reuse this ID.") from None


def approve_manual_plan(root, plan, league, approved_level, approved_budget, current_level):
    """Require explicit local console consent, never a mailbox approval flag."""
    snapshot, digest = _snapshot(plan, league, approved_level, approved_budget, current_level)
    approved, used = _paths(root, snapshot["id"])
    if os.path.lexists(approved) or os.path.lexists(used):
        raise BridgeError("Trade approval ID already recorded; use a new request ID.")
    print("Manual trade plan only. No API search, purchase or character change.")
    print(json.dumps(snapshot, indent=2, sort_keys=True))
    phrase = "APPROVE " + snapshot["id"] + " " + digest
    try:
        answer = input("To approve this exact plan, type " + phrase + "\n> ")
    except (EOFError, KeyboardInterrupt):
        raise BridgeError("Local trade approval cancelled.") from None
    if answer != phrase:
        raise BridgeError("Local trade approval declined.")
    # Do not approve a plan that changed during confirmation.
    if _snapshot(plan, league, approved_level, approved_budget, current_level)[1] != digest:
        raise BridgeError("Trade plan changed during approval.")
    issued = int(time.time())
    receipt = {"version": 1, "id": snapshot["id"], "digest": digest,
               "issuedAt": issued, "expiresAt": issued + APPROVAL_SECONDS}
    _write_once(approved, receipt)
    return receipt


def consume_manual_approval(root, plan, league, approved_level, approved_budget, current_level):
    """Claim consent once, before manual-plan intake; never execute a search."""
    snapshot, digest = _snapshot(plan, league, approved_level, approved_budget, current_level)
    approved, used = _paths(root, snapshot["id"])
    if os.path.lexists(used):
        raise BridgeError("Trade approval already consumed.")
    try:
        if approved.is_symlink():
            raise OSError("Invalid approval file.")
        receipt = read_local(approved, MAX_REQUEST)
    except (OSError, BridgeError):
        raise BridgeError("Valid local trade approval required.") from None
    if (not isinstance(receipt, dict) or set(receipt) != RECEIPT_FIELDS
            or type(receipt["version"]) is not int or receipt["version"] != 1
            or receipt["id"] != snapshot["id"] or receipt["digest"] != digest
            or type(receipt["issuedAt"]) is not int or type(receipt["expiresAt"]) is not int
            or receipt["issuedAt"] <= 0
            or receipt["expiresAt"] != receipt["issuedAt"] + APPROVAL_SECONDS
            or not receipt["issuedAt"] <= int(time.time()) < receipt["expiresAt"]):
        raise BridgeError("Trade approval invalid, changed or expired.")
    # A concurrent claimant cannot win exclusive creation of the same marker.
    _write_once(used, receipt)
    return receipt
