"""Offline gem mailbox schema and ranking-evidence regressions."""
import copy
import unittest

from ai_trade_mailbox import BridgeError, validate_request, validate_report

CRIT = "Metadata/Items/Gems/SkillGemSupportIncreasedCriticalStrikes"
DAMAGE = "Metadata/Items/Gems/SkillGemSupportIncreasedCriticalDamage"


def change(index=2, gem_id=CRIT):
    return dict(gemIndex=index, expectedGemId=gem_id, expectedLevel=18,
                expectedQuality=0, gemId=gem_id, level=18, quality=20)


def request():
    return dict(version=1, kind="gem", id="gem-test", league="Covens", expectedLevel=78,
                candidates=[dict(id="quality", groupIndex=1, changes=[change()])])


def report():
    job = request()
    baseline = dict(CharacterLevel=78, AIGemPreservationCategories=7,
                    CombinedDPS=100, TotalEHP=100, Life=100, LifeUnreserved=90,
                    Mana=100, ManaUnreserved=50, Str=100, Dex=100, Int=100,
                    FireResist=75, ColdResist=75, LightningResist=75, ChaosResist=0, ManaCost=10)
    stats = {k: v for k, v in baseline.items() if k != "CharacterLevel"}
    stats.update({key: 1 for key in (
        "AIGemPreservationMet", "AIGemAttributesMet", "AIGemSocketsMet", "AIGemSupportsMet",
        "AIGemActiveSkillsMet", "AIGemTriggersMet", "AIGemRequirementsMet",
        "AttributeRequirementsMet", "ElementalResistanceCapsMet", "AIGemItemsMet", "AIGemMainSkillMet",
        "AIGemCompatibility", "AIGemResourceStatus", "AIGemResourceActivationMet",
        "AIGemResourceReservationMet", "AIResourceManaComplete", "AIResourceLifeComplete",
        "AIGemScoreKnown")})
    stats.update(AIGemChanges=0, AIGemResourceUnaffordableSkills=0,
                 AIGemResourceUnsupportedCosts=0, AIGemResourceManaReserved=50,
                 AIGemResourceLifeReserved=10, AIManaFullPoolBurstMargin=5,
                 AIManaAllRatesCombatMargin=5, AIRecoveryLifeAllRatesCombatMargin=5,
                 AIGemResourceLifeBurstMargin=80, AIResourceSkillCount=3,
                 AIResourceCalculatedCount=3, AIGemRecommendationEligible=0,
                 AIGemWeightedGain=0, AIGemRank=2)
    for key in ("CombinedDPS", "TotalEHP", "Life", "LifeUnreserved", "ManaUnreserved"):
        stats["AIGemDelta" + key] = 0
    reference = dict(id="reference", status="evaluated", changes=0, score=0, stats=stats)
    candidate = copy.deepcopy(reference)
    candidate.update(id="quality", changes=1, score=4)
    candidate["stats"].update(CombinedDPS=110, AIGemDeltaCombinedDPS=10, AIGemChanges=1,
                              AIGemWeightedGain=4, AIGemGainPerChange=4, AIGemRank=1,
                              AIGemRecommendationEligible=1)
    return dict({k: job[k] for k in ("version", "kind", "id", "league")},
                status="ok", generatedAt=1, baseline=baseline, candidates=[candidate, reference])


class GemMailboxTests(unittest.TestCase):
    def test_valid_request(self):
        job = request()
        self.assertEqual(validate_request(job, "Covens", 100, 1), job)

    def test_valid_combination(self):
        job = request()
        job["candidates"][0]["changes"].append(change(3, DAMAGE))
        self.assertEqual(validate_request(job, "Covens", 100, 1), job)

    def test_invalid_requests(self):
        def row(r):
            return r["candidates"][0]

        def gem(r):
            return row(r)["changes"][0]

        mutations = [
            lambda r: r.update(version=True),
            lambda r: r.update(version=2),
            lambda r: r.update(id="../unsafe"),
            lambda r: r.update(league="wrong"),
            lambda r: r.update(expectedLevel=0),
            lambda r: r.update(expectedLevel=78.0),
            lambda r: r.update(extra=True),
            lambda r: r.update(candidates=[]),
            lambda r: r.update(candidates={}),
            lambda r: r.update(candidates=r["candidates"] * 2),
            lambda r: row(r).update(id="reference"),
            lambda r: row(r).update(groupIndex=0),
            lambda r: row(r).update(groupIndex=True),
            lambda r: row(r).update(changes=[]),
            lambda r: row(r).update(changes=[change(), change()]),
            lambda r: row(r).update(changes=[change(i) for i in range(1, 5)]),
            lambda r: gem(r).update(expectedGemId="Sunder"),
            lambda r: gem(r).update(gemId="../unsafe"),
            lambda r: gem(r).pop("expectedLevel"),
            lambda r: gem(r).update(expectedQuality=-1),
            lambda r: gem(r).update(level=42),
            lambda r: gem(r).update(quality=24),
            lambda r: gem(r).update(gemIndex=True),
            lambda r: gem(r).update(extra=True),
            lambda r: gem(r).update(quality=0),
            lambda r: r.update(candidates=[dict(id=str(i), groupIndex=1, changes=[change()]) for i in range(5)]),
        ]
        for index, mutate in enumerate(mutations):
            with self.subTest(case=index):
                job = request()
                mutate(job)
                with self.assertRaises(BridgeError):
                    validate_request(job, "Covens", 100, 1)

    def test_valid_report(self):
        self.assertEqual(validate_report(report(), request()), report())

    def test_rejected_candidate(self):
        result = report()
        ref = result["candidates"][1]
        ref["stats"]["AIGemRank"] = 1
        result["candidates"] = [ref, dict(id="quality", status="rejected", reason="gem unavailable",
                                         code=12, preservationCategories=7)]
        self.assertEqual(validate_report(result, request()), result)
        result["candidates"][1]["preservationCategories"] = 6
        with self.assertRaises(BridgeError):
            validate_report(result, request())

    def test_error_report(self):
        result = {k: report()[k] for k in ("version", "kind", "id", "league", "generatedAt")}
        result.update(status="error", reason="offline calculation unavailable")
        self.assertEqual(validate_report(result, request()), result)

    def test_invalid_reports(self):
        def stats(r):
            return r["candidates"][0]["stats"]

        mutations = [
            lambda r: r.update(id="other"),
            lambda r: r.update(generatedAt=True),
            lambda r: r.update(extra=True),
            lambda r: r["baseline"].update(CharacterLevel=79),
            lambda r: r["baseline"].update(AIGemPreservationCategories=6),
            lambda r: r["candidates"].pop(),
            lambda r: r["candidates"][0].update(id="reference"),
            lambda r: r["candidates"][0].update(changes=2),
            lambda r: stats(r).update(AIGemChanges=2),
            lambda r: stats(r).update(AIGemPreservationMet=0),
            lambda r: stats(r).update(AIGemPreservationCategories=6),
            lambda r: stats(r).update(AIGemSupportsMet=0),
            lambda r: stats(r).update(AIGemRequirementsMet=-1),
            lambda r: stats(r).update(AIGemResourceActivationMet=0),
            lambda r: stats(r).update(AIManaFullPoolBurstMargin=-1),
            lambda r: stats(r).update(AIGemResourceLifeBurstMargin=0),
            lambda r: stats(r).update(AIResourceCalculatedCount=2),
            lambda r: stats(r).update(AIGemResourceUnsupportedCosts=1),
            lambda r: stats(r).update(AIGemResourceManaReserved=51),
            lambda r: stats(r).update(AIGemDeltaCombinedDPS=11),
            lambda r: stats(r).update(AIGemGainPerChange=5),
            lambda r: stats(r).update(AIGemRecommendationEligible=0),
            lambda r: stats(r).update(AIGemRank=2),
            lambda r: r["candidates"][0].update(score=3),
            lambda r: stats(r).update(Life=float("nan")),
            lambda r: r["candidates"][1]["stats"].update(CombinedDPS=99),
            lambda r: r["candidates"].reverse(),
            lambda r: r["candidates"][0].update(score=float("inf")),
        ]
        for index, mutate in enumerate(mutations):
            with self.subTest(case=index):
                result = report()
                mutate(result)
                with self.assertRaises(BridgeError):
                    validate_report(result, request())

    def test_resource_failure_cannot_recommend(self):
        result = report()
        cand, ref = result["candidates"]
        cand["stats"].update(AIGemResourceActivationMet=0, AIGemResourceUnaffordableSkills=1,
                             AIGemResourceStatus=0, AIGemRecommendationEligible=0, AIGemRank=2)
        ref["stats"]["AIGemRank"] = 1
        result["candidates"] = [ref, cand]
        self.assertEqual(validate_report(result, request()), result)
        cand["stats"]["AIGemRecommendationEligible"] = 1
        with self.assertRaises(BridgeError):
            validate_report(result, request())

    def test_unknown_reference_blocks_positive_recommendation(self):
        result = report()
        cand, ref = result["candidates"]
        ref["stats"].update(AIGemResourceActivationMet=-1, AIGemResourceStatus=-1)
        with self.assertRaises(BridgeError):
            validate_report(result, request())
        cand["stats"]["AIGemRecommendationEligible"] = 0
        self.assertEqual(validate_report(result, request()), result)

    def test_unknown_candidate_score(self):
        result = report()
        cand, ref = result["candidates"]
        del cand["score"]
        for k in ("AIGemWeightedGain", "AIGemGainPerChange", "CombinedDPS", "AIGemDeltaCombinedDPS"):
            del cand["stats"][k]
        cand["stats"].update(AIGemScoreKnown=0, AIGemRecommendationEligible=0, AIGemRank=2)
        ref["stats"]["AIGemRank"] = 1
        result["candidates"] = [ref, cand]
        self.assertEqual(validate_report(result, request()), result)


if __name__ == "__main__":
    unittest.main()
