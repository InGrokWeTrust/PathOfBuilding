"""Pure orchestration of existing native optimisation request contracts.

A plan is not permission to execute. No file writes, network calls, searches,
candidate discovery, purchases, point spending or saved-build edits here.
"""
import copy
import hashlib
import json

from ai_build_assessment import validate_request as validate_assessment_request
from ai_build_assessment import validate_report as validate_assessment_report
from ai_trade_mailbox import BridgeError, MAX_REQUEST, validate_request
from ai_trade_search import validate_trade_search_plan

ENGINES = {
    "equipment": ("trade_search", {"slot", "maxChaos", "maxCandidates"}),
    "passives": ("passive", {"confirmedFree", "refundBudget", "candidates"}),
    "gems": ("gem", {"candidates"}),
    "resources": ("reservation", {"candidates"}),
}


def digest(value):
    try:
        encoded = json.dumps(value, sort_keys=True, separators=(",", ":"),
                             ensure_ascii=True, allow_nan=False).encode("ascii")
    except (TypeError, ValueError, UnicodeError, RecursionError):
        raise BridgeError("Invalid orchestration data.") from None
    return hashlib.sha256(encoded).hexdigest()


def build_plan(report, league, approved_level, approved_budget, inputs=None):
    """Derive ordered tasks, optionally binding explicitly supplied candidates.

    Each request uses an independent unchanged baseline, not a cumulative
    upgrade sequence. A future executor must recheck freshness, local consent,
    current build evidence and results before dispatch or recommendation.
    """
    if (type(approved_level) is not int or not 1 <= approved_level <= 100
            or type(approved_budget) is not int or not 1 <= approved_budget <= 10000
            or not isinstance(league, str) or not league):
        raise BridgeError("Invalid local orchestration scope.")
    if type(report) is not dict or report.get("status") != "ok":
        raise BridgeError("Successful native assessment required.")
    raw = {k: v for k, v in report.items() if k not in {"assessment", "orchestration"}}
    stats = raw.get("baseline")
    if type(stats) is not dict:
        raise BridgeError("Missing assessment baseline.")
    job = {"version": 1, "kind": "assessment", "id": raw.get("id"),
           "league": league, "expectedLevel": stats.get("CharacterLevel")}
    validate_assessment_request(job, league, approved_level)
    validated = validate_assessment_report(raw, job)
    assessment = validated["assessment"]
    if "assessment" in report and report["assessment"] != assessment:
        raise BridgeError("Assessment priorities do not match native evidence.")
    if "orchestration" in report and report["orchestration"] != build_plan(raw, league, approved_level, approved_budget):
        raise BridgeError("Published orchestration does not match evidence and local scope.")
    if inputs is None:
        inputs = {}
    if type(inputs) is not dict or set(inputs) - set(ENGINES):
        raise BridgeError("Unsupported orchestration input.")
    if any(type(v) is not dict or set(v) != ENGINES[k][1] for k, v in inputs.items()):
        raise BridgeError("Unexpected candidate input fields.")
    try:
        if len(json.dumps(inputs, indent=2, allow_nan=False).encode("utf-8")) > MAX_REQUEST:
            raise BridgeError("Orchestration input exceeds size limit.")
    except (TypeError, ValueError, UnicodeError, RecursionError):
        raise BridgeError("Invalid orchestration input.") from None

    reference = digest(raw)
    domains = {}
    for priority in assessment["priorities"]:
        domains.setdefault(priority["domain"], []).append(priority["code"])
    if "resources" in inputs:
        domains.setdefault("resources", ["evaluate_reservation"])
    blocked = bool(assessment["repairCount"] or assessment["verifyCount"])
    tasks = []
    for domain, reasons in domains.items():
        kind, _ = ENGINES[domain]
        task = {"domain": domain, "engine": kind, "reasons": reasons,
                "state": "reference_blocked" if blocked else "input_required",
                "request": None, "requiresLocalApproval": int(kind == "trade_search")}
        if domain in inputs:
            supplied = copy.deepcopy(inputs[domain])
            request = {"version": 1, "kind": kind, "league": league,
                       "expectedLevel": job["expectedLevel"], **supplied}
            if kind == "trade_search":
                request.update(realm="pc", source="manual", currency="chaos",
                               maxLevel=job["expectedLevel"], minResistance={})
            elif kind == "passive":
                used = stats.get("AIProgressionPointsUsed")
                headroom = stats.get("AIProgressionPointHeadroom")
                if (stats["AIProgressionPointCeilingMet"] != 1 or type(used) is not int
                        or type(headroom) is not int or type(supplied["confirmedFree"]) is not int
                        or not 0 <= supplied["confirmedFree"] <= headroom):
                    raise BridgeError("Passive input exceeds evidenced point ceiling.")
                request["expectedPointsUsed"] = used
            request["id"] = "orch-" + digest({"reference": reference, "request": request})[:48]
            if kind == "trade_search":
                validate_trade_search_plan(request, league, approved_level, approved_budget)
            else:
                validate_request(request, league, approved_level, approved_budget)
            if not blocked:
                task["request"] = request
                task["state"] = "approval_required" if kind == "trade_search" else "prepared_offline"
        task["order"] = len(tasks) + 1
        tasks.append(task)
    return {"version": 1, "assessmentId": job["id"], "assessmentGeneratedAt": raw["generatedAt"],
            "referenceDigest": reference, "expectedLevel": job["expectedLevel"],
            "league": league, "maxChaos": approved_budget, "referenceBlocked": int(blocked),
            "tasks": tasks, "dispatchAuthorized": 0, "recommendationEligible": 0,
            "marketConfirmed": 0}
