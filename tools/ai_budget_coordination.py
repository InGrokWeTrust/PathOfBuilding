"""Cross-engine budget comparison; no spending, dispatch or market actions.

Only compare independently validated native alternatives. Never sum gains
or reserve money for multiple alternatives without a native combined result.
"""
import argparse
import json
import math
import os
from pathlib import Path

from ai_build_orchestration import build_plan
from ai_trade_mailbox import (BridgeError, CHAOS_SCALE, MAX_REQUEST, MAX_REPORT,
                              budget_close, chaos_units, finite_number, read_local,
                              validate_request, validate_report)
from ai_trade_transport import load_batch, validate_plan, validate_result

WEIGHTS = {"CombinedDPS": 1, "TotalEHP": 1, "Life": 0.5}
ELIGIBILITY = {"passive": "AIPassiveRecommendationEligible",
               "gem": "AIGemRecommendationEligible",
               "reservation": "AIReservationRecommendationEligible"}


def coordinate_budget(assessment, league, level, max_chaos, evaluations, *, root=None):
    """Use existing request/report validators. Costs for non-equipment actions
    must be explicit caller estimates in chaos, or absent (unknown).
    A zero estimate is not an assertion that the action is free in game.
    """
    plan = build_plan(assessment, league, level, max_chaos)
    if plan["referenceBlocked"]:
        raise BridgeError("Assessment reference is blocked.")
    if type(evaluations) is not list or len(evaluations) > 4:
        raise BridgeError("Expected at most four engine evaluations.")
    base = assessment["baseline"]
    rows, kinds, request_ids = [], set(), set()
    cap = max_chaos * CHAOS_SCALE
    for envelope in evaluations:
        if type(envelope) is not dict or set(envelope) != {"request", "report", "prices"}:
            raise BridgeError("Invalid budget coordination envelope.")
        job, report, prices = (envelope[k] for k in ("request", "report", "prices"))
        if type(job) is not dict or type(report) is not dict or type(prices) is not dict:
            raise BridgeError("Invalid evaluation input.")
        kind = job.get("kind")
        if kind not in (*ELIGIBILITY, "budget", "trade_search"):
            raise BridgeError("Unsupported coordination engine.")
        domain = "equipment" if kind in ("budget", "trade_search") else kind
        if domain in kinds:
            raise BridgeError("Duplicate engine evaluation.")
        kinds.add(domain)
        if kind == "trade_search":
            if root is None:
                raise BridgeError("Local consumed approval evidence required.")
            validate_plan(job, league, level, max_chaos)
            batch = load_batch(root, job)
            validate_result(report, job, batch)
        else:
            validate_request(job, league, level, max_chaos)
            validate_report(report, job)
        if (job["id"] in request_ids or job["expectedLevel"] != plan["expectedLevel"]
                or report["status"] != "ok" or report["generatedAt"] < plan["assessmentGeneratedAt"]):
            raise BridgeError("Evaluation is stale, duplicate or incomplete.")
        request_ids.add(job["id"])
        if kind == "passive" and (job["expectedPointsUsed"] != base.get("AIProgressionPointsUsed")
                or job["confirmedFree"] > base.get("AIProgressionPointHeadroom", -1)):
            raise BridgeError("Passive point context differs from assessment.")
        reference = report["evaluation"]["reference"] if kind == "trade_search" else report["baseline"]
        # Metric equality is a necessary check, not a full character identity
        # proof; the executor must additionally bind current build context.
        if (any(not budget_close(reference.get(k), base[k]) or base[k] <= 0 for k in WEIGHTS)
                or any(not budget_close(v, base[k]) for k, v in reference.items() if k in base)):
            raise BridgeError("Evaluation baseline differs from assessment.")
        if kind == "budget":
            candidates = [r for r in report["allocations"] if r["id"] != "current"]
        elif kind == "trade_search":
            candidates = report["evaluation"]["rows"]
        else:
            candidates = [r for r in report["candidates"] if r["id"] != "reference"]
        ids = {r["id"] for r in candidates}
        if set(prices) - ids or (kind in ("budget", "trade_search") and prices):
            raise BridgeError("Unexpected or overridden candidate price.")
        for candidate in candidates:
            key = candidate["id"]
            stats = candidate.get("stats", {})
            if kind == "budget":
                # Excluded subsets are not evaluated scenarios, even if priced.
                gain, valid = candidate.get("gain"), candidate["eligible"] == 1
                price = candidate.get("cost")
            elif kind == "trade_search":
                gain, valid = candidate.get("score"), candidate["scenarioEligible"] == 1
                price = candidate["cost"]
            else:
                gain, valid = candidate.get("score"), stats.get(ELIGIBILITY[kind]) == 1
                price = prices.get(key)
            units = None if price is None else chaos_units(price)
            if valid:
                if not finite_number(gain) or any(not finite_number(stats.get(k)) or stats[k] < 0 for k in WEIGHTS):
                    raise BridgeError("Missing native score evidence.")
                expected = (sum(stats[k] / base[k] * w for k, w in WEIGHTS.items()) / 2.5 - 1) * 100
                if not math.isclose(gain, expected, rel_tol=1e-6, abs_tol=1e-6):
                    raise BridgeError("Candidate weighted score mismatch.")
            row = {"requestId": job["id"], "id": key, "engine": kind,
                   "gain": gain, "cost": price,
                   "remaining": None if units is None else (cap-units)/CHAOS_SCALE,
                   "perChaos": None, "marketConfirmed": 0, "recommendationEligible": 0}
            if not valid:
                row["classification"] = "not_validated_improvement"
            elif units is None:
                row["classification"] = "unknown_price"
            elif units > cap:
                row["classification"] = "over_budget"
            else:
                row["classification"] = "validated_alternative"
                if units:
                    row["perChaos"] = gain / price
                    if not finite_number(row["perChaos"]):
                        raise BridgeError("Unbounded budget efficiency.")
            rows.append(row)
    eligible = [r for r in rows if r["classification"] == "validated_alternative"]
    def identity(r):
        return (r["requestId"], r["id"])
    def best(candidates, key):
        return dict(min(candidates, key=key)) if candidates else None
    rows.sort(key=lambda r: (r["classification"] != "validated_alternative",
                             -(r["gain"] or 0), r["cost"] is None, r["cost"] or 0, identity(r)))
    paid = [r for r in eligible if r["perChaos"] is not None]
    zero = [r for r in eligible if r["cost"] == 0]
    return {"version": 1, "assessmentId": plan["assessmentId"],
            "referenceDigest": plan["referenceDigest"], "maxChaos": max_chaos,
            "rows": rows,
            "bestPerformance": best(eligible, lambda r: (-r["gain"], r["cost"], identity(r))),
            "bestPaidValue": best(paid, lambda r: (-r["perChaos"], -r["gain"], r["cost"], identity(r))),
            "bestZeroCostEstimate": best(zero, lambda r: (-r["gain"], identity(r))),
            "retainCurrent": int(not eligible), "allocatedChaos": 0,
            "combinedGainKnown": 0, "dispatchAuthorized": 0,
            "marketConfirmed": 0, "recommendationEligible": 0}


def main():
    """Read-only local integration check for an existing budget mailbox result."""
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--assessment", required=True)
    p.add_argument("--league", required=True)
    p.add_argument("--level", required=True, type=int)
    p.add_argument("--max-chaos", required=True, type=int)
    args = p.parse_args()
    try:
        from ai_trade_mailbox import ID
        if not ID.fullmatch(args.assessment):
            raise BridgeError("Invalid assessment ID.")
        root = Path(os.environ["LOCALAPPDATA"]) / "PoBTradeBridge"
        assessment = read_local(root / ("result-" + args.assessment + ".json"), MAX_REPORT)
        job = read_local(root / "request.json", MAX_REQUEST)
        if job.get("kind") != "budget":
            raise BridgeError("Expected existing native budget request.")
        validate_request(job, args.league, args.level, args.max_chaos)
        report = read_local(root / ("result-" + job["id"] + ".json"), MAX_REPORT)
        summary = coordinate_budget(assessment, args.league, args.level, args.max_chaos,
                                    [{"request": job, "report": report, "prices": {}}], root=root)
        print(json.dumps(summary, indent=2, allow_nan=False))
        return 0
    except (BridgeError, OSError, ValueError, KeyError, TypeError):
        print("Budget coordination stopped: invalid or unavailable local evidence.")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
