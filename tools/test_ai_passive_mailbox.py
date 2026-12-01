"""Offline passive mailbox schema regression tests. No network or PoB required."""
import copy
import unittest

from ai_trade_mailbox import BridgeError, validate_request, validate_report


def request():
    return {
        "version": 1, "kind": "passive", "id": "schema-test", "league": "Covens",
        "expectedLevel": 78, "expectedPointsUsed": 101, "confirmedFree": 0,
        "refundBudget": 1,
        "candidates": [{"id": "swap", "add": [223], "remove": [2225]}],
    }


def report():
    common = {k: request()[k] for k in ("version", "kind", "id", "league")}
    baseline = {"CharacterLevel": 78, "AIPassivePointsUsed": 101,
                "AIPassivePointCeiling": 101, "AIPassivePreservationCategories": 7,
                "CombinedDPS": 100, "TotalEHP": 100, "Life": 100, "Mana": 100, "ManaUnreserved": 50}
    stats = {key: 1 for key in (
        "AttributeRequirementsMet", "ElementalResistanceCapsMet", "MainSkillManaAffordable",
        "AISocketRequirementsMet", "AIPassiveItemsMet", "AIPassiveSkillsMet",
        "AIPassiveMainSkillMet", "AIPassiveMainLifeAffordable", "AIPassiveCompatibility",
        "AIPassiveResourceStatus", "AIResourceManaComplete", "AIResourceLifeComplete",
        "AIPassiveScoreKnown")}
    stats.update({k: baseline[k] for k in ("CombinedDPS", "TotalEHP", "Life", "Mana", "ManaUnreserved")})
    stats.update(AIManaFullPoolBurstMargin=5, AIManaAllRatesCombatMargin=5,
                 AIRecoveryLifeAllRatesCombatMargin=5, AIPassiveRecommendationEligible=0,
                 AIPassiveWeightedGain=0, AIPassiveRank=1)
    reference = {"id": "reference", "status": "evaluated", "score": 0,
                 "pointsAdded": 0, "refundsRequired": 0, "pointsAfter": 101, "stats": stats}
    candidate = copy.deepcopy(reference)
    candidate.update(id="swap", score=-4, pointsAdded=1, refundsRequired=1)
    candidate["stats"].update(CombinedDPS=90, AIPassiveWeightedGain=-4, AIPassiveRank=2,
                              AIPassiveGainPerChange=-2, AIPassivePreservationCategories=7)
    return dict(common, status="ok", generatedAt=1, baseline=baseline,
                candidates=[reference, candidate])


class PassiveMailboxTests(unittest.TestCase):
    def test_valid_request(self):
        job = request()
        self.assertEqual(validate_request(job, "Covens", 100, 1), job)

    def test_invalid_requests(self):
        mutations = [
            ("version", True), ("version", 2), ("id", "../unsafe"),
            ("league", "wrong"), ("expectedLevel", 0), ("expectedLevel", 78.5),
            ("expectedPointsUsed", 301), ("confirmedFree", 7), ("refundBudget", -1),
            ("refundBudget", True), ("extra", 1), ("candidates", []),
            ("candidates", [{"id": "reference", "add": [1], "remove": []}]),
            ("candidates", [{"id": "swap", "add": [1, 1], "remove": []}]),
            ("candidates", [{"id": "swap", "add": [1], "remove": [1]}]),
            ("candidates", [{"id": "swap", "add": {}, "remove": [2]}]),
            ("candidates", [{"id": "swap", "add": [True], "remove": []}]),
            ("candidates", [{"id": "swap", "add": [0], "remove": []}]),
            ("candidates", [{"id": "swap", "add": [1.0], "remove": []}]),
            ("candidates", [{"id": "swap", "add": list(range(1, 8)), "remove": []}]),
            ("candidates", [{"id": "swap", "add": [], "remove": []}]),
            ("candidates", request()["candidates"] * 2),
            ("candidates", [{"id": str(i), "add": [i+1], "remove": []} for i in range(5)]),
        ]
        for key, value in mutations:
            with self.subTest(key=key, value=value):
                job = request()
                job[key] = value
                with self.assertRaises(BridgeError):
                    validate_request(job, "Covens", 100, 1)

    def test_valid_report(self):
        self.assertEqual(validate_report(report(), request()), report())

    def test_rejected_candidate(self):
        result = report()
        result["candidates"][1] = {"id": "swap", "status": "rejected",
                                   "reason": "passive unavailable", "code": 13}
        self.assertEqual(validate_report(result, request()), result)

    def test_error_report(self):
        result = {k: report()[k] for k in ("version", "kind", "id", "league", "generatedAt")}
        result.update(status="error", reason="offline calculation unavailable")
        self.assertEqual(validate_report(result, request()), result)

    def test_invalid_reports(self):
        mutations = [
            lambda r: r.update(id="different"),
            lambda r: r.update(generatedAt=True),
            lambda r: r.update(extra="not permitted"),
            lambda r: r["baseline"].update(CharacterLevel=79),
            lambda r: r["baseline"].update(CharacterLevel=78.0),
            lambda r: r["baseline"].update(AIPassivePointsUsed=100),
            lambda r: r["baseline"].update(AIPassivePointCeiling=100),
            lambda r: r["baseline"].update(AIPassivePreservationCategories=6),
            lambda r: r["candidates"].pop(),
            lambda r: r["candidates"][1].update(id="reference"),
            lambda r: r["candidates"][1].update(pointsAfter=100),
            lambda r: r["candidates"][1].update(refundsRequired=0),
            lambda r: r["candidates"][1]["stats"].update(AIPassivePreservationCategories=6),
            lambda r: r["candidates"][1]["stats"].update(AttributeRequirementsMet=0),
            lambda r: r["candidates"][1]["stats"].update(AIManaAllRatesCombatMargin=-1),
            lambda r: r["candidates"][1]["stats"].update(AIResourceLifeComplete=0),
            lambda r: r["candidates"][1]["stats"].update(AIPassiveGainPerChange=-1),
            lambda r: r["candidates"][1]["stats"].update(AIPassiveRecommendationEligible=1),
            lambda r: r["candidates"][1]["stats"].update(AIPassiveRank=1),
            lambda r: r["candidates"][1].update(score=-3),
            lambda r: r["candidates"][1]["stats"].update(Life=float("nan")),
            lambda r: r["candidates"][0]["stats"].update(CombinedDPS=99),
            lambda r: r["candidates"].reverse(),
            lambda r: r["candidates"][1].update(score=float("inf")),
        ]
        for index, mutate in enumerate(mutations):
            with self.subTest(case=index):
                result = report()
                mutate(result)
                with self.assertRaises(BridgeError):
                    validate_report(result, request())

    def test_positive_recommendation_requires_reference_evidence(self):
        result = report()
        reference, candidate = result["candidates"]
        candidate.update(score=4)
        candidate["stats"].update(CombinedDPS=110, AIPassiveWeightedGain=4,
                                  AIPassiveGainPerChange=2, AIPassiveRank=1,
                                  AIPassiveRecommendationEligible=1)
        reference["stats"]["AIPassiveRank"] = 2
        result["candidates"] = [candidate, reference]
        self.assertEqual(validate_report(result, request()), result)
        reference["stats"].update(AttributeRequirementsMet=0, AIPassiveCompatibility=0)
        with self.assertRaises(BridgeError):
            validate_report(result, request())

    def test_unknown_score(self):
        result = report()
        candidate = result["candidates"][1]
        del candidate["score"]
        for key in ("AIPassiveWeightedGain", "AIPassiveGainPerChange", "CombinedDPS"):
            del candidate["stats"][key]
        candidate["stats"]["AIPassiveScoreKnown"] = 0
        self.assertEqual(validate_report(result, request()), result)


if __name__ == "__main__":
    unittest.main()
