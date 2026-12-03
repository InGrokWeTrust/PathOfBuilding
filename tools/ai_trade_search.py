"""Offline Stage 4.1 search-plan contract; never performs or authorises a search.

Deliberately not routed by the mailbox or Trader until approval handling exists.
A valid plan is not permission to execute it.
"""
import json

from ai_trade_mailbox import BridgeError, ELEMENTS, ID, MAX_REQUEST, SLOTS

MAX_INITIAL_CHAOS = 10
MAX_CANDIDATES = 10
FIELDS = frozenset({
    "version", "kind", "id", "realm", "league", "slot", "expectedLevel",
    "maxLevel", "maxChaos", "maxCandidates", "currency", "source",
    "minResistance",
})


def validate_trade_search_plan(plan, league, approved_level, approved_budget):
    """Validate a manual-only search plan against local limits; no side effects."""
    def reject():
        raise BridgeError("Invalid bounded trade search plan.")

    def bounded_int(value, low, high):
        return type(value) is int and low <= value <= high

    if not isinstance(plan, dict) or set(plan) != FIELDS:
        reject()
    if not bounded_int(approved_level, 1, 100) or not bounded_int(approved_budget, 1, 10000):
        reject()
    if not bounded_int(plan["version"], 1, 1) or plan["kind"] != "trade_search":
        reject()
    if not isinstance(plan["id"], str) or not ID.fullmatch(plan["id"]):
        reject()
    if (plan["realm"] != "pc" or not isinstance(league, str) or not league
            or plan["league"] != league or not isinstance(plan["slot"], str)
            or plan["slot"] not in SLOTS):
        reject()
    if plan["source"] != "manual" or plan["currency"] != "chaos":
        reject()
    if not bounded_int(plan["expectedLevel"], 1, approved_level):
        reject()
    if not bounded_int(plan["maxLevel"], 1, plan["expectedLevel"]):
        reject()
    if not bounded_int(plan["maxChaos"], 1, min(MAX_INITIAL_CHAOS, approved_budget)):
        reject()
    if not bounded_int(plan["maxCandidates"], 1, MAX_CANDIDATES):
        reject()
    minimums = plan["minResistance"]
    if (not isinstance(minimums, dict) or set(minimums) - ELEMENTS
            or any(not bounded_int(value, 0, 200) for value in minimums.values())):
        reject()
    try:
        size = len(json.dumps(plan, indent=2, allow_nan=False).encode("utf-8"))
    except (TypeError, ValueError, UnicodeError):
        reject()
    if size > MAX_REQUEST:
        reject()
    return plan
