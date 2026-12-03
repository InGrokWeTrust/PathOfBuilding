"""Offline reservation mailbox request, ranking and evidence regressions."""
import copy
import unittest

from ai_trade_mailbox import BridgeError, validate_request, validate_report
from test_ai_gem_mailbox import report as gem_report

CLARITY = "Metadata/Items/Gems/SkillGemClarity"


def change(group=1, index=1):
    return dict(groupIndex=group, gemIndex=index, expectedGemId=CLARITY,
                expectedLevel=1, expectedQuality=0, gemId=CLARITY, level=2, quality=0)


def request():
    return dict(version=1, kind="reservation", id="reservation-test", league="Covens",
                expectedLevel=78, candidates=[
                    dict(id="efficiency", changes=[], efficiency=dict(scope="All", delta=20)),
                    dict(id="aura", changes=[change()]),
                    dict(id="stale", changes=[change(2)])])


def report():
    job = request()
    base = gem_report()["baseline"]
    base.pop("AIGemPreservationCategories")
    base.update(AIReservationPreservationCategories=7, LifeReserved=10, ManaReserved=50)
    stats = copy.deepcopy(gem_report()["candidates"][1]["stats"])
    stats.update(AIReservationPreservationCategories=7, LifeReserved=10, ManaReserved=50)
    for key in ("AccountingMet", "PoolFit", "CoverageMet", "CompatibilityMet",
                "SustainabilityMet", "PreservationMet", "ValidationStatus", "ScoreKnown"):
        stats["AIReservation" + key] = 1
    stats.update(AIReservationWeightedGain=0, AIReservationHypotheticalModifier=0,
                 AIReservationChanges=0, AIReservationScenarioEligible=0,
                 AIReservationRecommendationEligible=0, AIReservationRank=3)
    for pool, reserved in (("Life", 10), ("Mana", 50)):
        prefix = "AIReservation" + pool
        stats.update({prefix + "Max": 100, prefix + "NativeRawReserved": reserved,
                      prefix + "NativeReserved": reserved, prefix + "NativeUnreserved": 100-reserved,
                      prefix + "PoolKnown": 1, prefix + "AccountingMet": 1,
                      prefix + "ContributionsMet": 1, prefix + "Overreserved": 0})
    for key in ("CombinedDPS", "TotalEHP", "Life", "LifeUnreserved", "ManaUnreserved"):
        stats["AIReservationDelta" + key] = 0
    ref = dict(id="reference", status="evaluated", changes=0, score=0, stats=stats)
    aura = copy.deepcopy(ref)
    aura.update(id="aura", changes=1, score=4)
    aura["stats"].update(AIGemChanges=1, CombinedDPS=110, AIReservationChanges=1,
                         AIReservationDeltaCombinedDPS=10, AIReservationRank=2,
                         AIReservationWeightedGain=4, AIReservationGainPerChange=4,
                         AIReservationScenarioEligible=1, AIReservationRecommendationEligible=1)
    eff = copy.deepcopy(ref)
    eff.update(id="efficiency", changes=1, score=8)
    eff["stats"].update(TotalEHP=120, AIReservationChanges=1, AIReservationHypotheticalModifier=1,
                        AIReservationDeltaTotalEHP=20, AIReservationRank=1,
                        AIReservationWeightedGain=8, AIReservationGainPerChange=8,
                        AIReservationScenarioEligible=1, AIReservationRecommendationEligible=0)
    stale = dict(id="stale", status="rejected", reason="reservation unavailable", code=12, preservationCategories=7)
    return dict({k: job[k] for k in ("version", "kind", "id", "league")},
                status="ok", generatedAt=1, baseline=base, candidates=[eff, aura, ref, stale])


class ReservationMailboxTests(unittest.TestCase):
    def test_valid_request(self):
        job = request()
        self.assertEqual(validate_request(job, "Covens", 100, 1), job)

    def test_combined_and_four_changes(self):
        job = request()
        job["candidates"][0]["changes"] = [change(i) for i in range(1, 5)]
        self.assertEqual(validate_request(job, "Covens", 100, 1), job)
        job["candidates"][0]["changes"] = [change()]
        self.assertEqual(validate_request(job, "Covens", 100, 1), job)

    def test_invalid_requests(self):
        mutations = [
            lambda r: r.update(version=True), lambda r: r.update(expectedLevel=0),
            lambda r: r.update(id="../unsafe"), lambda r: r.update(league="wrong"),
            lambda r: r.update(candidates=[]), lambda r: r.update(extra=True),
            lambda r: r["candidates"][0].update(id="reference"),
            lambda r: r["candidates"][0].pop("efficiency"),
            lambda r: r["candidates"][0].update(efficiency=None),
            lambda r: r["candidates"][0]["efficiency"].update(scope="Unknown"),
            lambda r: r["candidates"][0]["efficiency"].update(delta=0),
            lambda r: r["candidates"][0]["efficiency"].update(delta=101),
            lambda r: r["candidates"][0]["efficiency"].update(delta=-51),
            lambda r: r["candidates"][0]["efficiency"].update(delta=True),
            lambda r: r["candidates"][0]["efficiency"].update(extra=1),
            lambda r: r["candidates"][1].update(changes=[change(), change()]),
            lambda r: r["candidates"][1].update(changes=[change(i) for i in range(1, 6)]),
            lambda r: r["candidates"][1]["changes"][0].update(groupIndex=0),
            lambda r: r["candidates"][1]["changes"][0].update(expectedLevel=1.0),
            lambda r: r["candidates"][1]["changes"][0].update(level=1),
            lambda r: r["candidates"][1]["changes"][0].update(gemId="../bad"),
            lambda r: r["candidates"][1]["changes"][0].update(quality=24),
        ]
        for i, mutate in enumerate(mutations):
            with self.subTest(i=i):
                job = request()
                mutate(job)
                with self.assertRaises(BridgeError):
                    validate_request(job, "Covens", 100, 1)

    def test_valid_report(self):
        result = report()
        self.assertEqual(validate_report(result, request()), result)

    def test_error_report(self):
        result = {k: v for k, v in report().items() if k not in ("baseline", "candidates")}
        result.update(status="error", reason="offline calculation unavailable")
        self.assertEqual(validate_report(result, request()), result)
        result["reason"] = "arbitrary private data"
        with self.assertRaises(BridgeError):
            validate_report(result, request())

    def test_invalid_report(self):
        mutations = [
            lambda r: r.update(id="other"), lambda r: r.update(generatedAt=0),
            lambda r: r["baseline"].update(CharacterLevel=77),
            lambda r: r["baseline"].update(AIReservationPreservationCategories=6),
            lambda r: r["candidates"].pop(),
            lambda r: r["candidates"][0].update(changes=0),
            lambda r: r["candidates"][0]["stats"].update(AIReservationHypotheticalModifier=0),
            lambda r: r["candidates"][0]["stats"].update(AIReservationRecommendationEligible=1),
            lambda r: r["candidates"][0]["stats"].update(AIReservationPreservationMet=0),
            lambda r: r["candidates"][0]["stats"].update(AIReservationManaNativeRawReserved=70),
            lambda r: r["candidates"][0]["stats"].update(AIReservationLifeAccountingMet=0),
            lambda r: r["candidates"][0]["stats"].update(AIGemRequirementsMet=0),
            lambda r: r["candidates"][0]["stats"].update(AIManaFullPoolBurstMargin=-1),
            lambda r: r["candidates"][0]["stats"].update(AIResourceCalculatedCount=1),
            lambda r: r["candidates"][0]["stats"].update(AIReservationValidationStatus=-1),
            lambda r: r["candidates"][0]["stats"].update(AIReservationWeightedGain=999),
            lambda r: r["candidates"][0]["stats"].update(AIReservationGainPerChange=999),
            lambda r: r["candidates"][0]["stats"].update(AIReservationDeltaLife=5),
            lambda r: r["candidates"][0]["stats"].update(AIReservationRank=2),
            lambda r: r["candidates"].reverse(),
            lambda r: r["candidates"][3].update(code=20),
            lambda r: r["candidates"][3].update(reason="arbitrary"),
            lambda r: r["candidates"][2]["stats"].update(AIReservationCoverageMet=-1),
        ]
        for i, mutate in enumerate(mutations):
            with self.subTest(i=i):
                result = report()
                mutate(result)
                with self.assertRaises(BridgeError):
                    validate_report(result, request())


if __name__ == "__main__":
    unittest.main()
