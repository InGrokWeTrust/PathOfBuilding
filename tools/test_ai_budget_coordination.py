"""Reuse existing native report-schema fixtures, without network or PoB."""
import copy
import unittest

from ai_build_assessment import CORE, GATES
from ai_budget_coordination import coordinate_budget
from ai_trade_mailbox import BridgeError
import test_ai_budget_mailbox as equipment
import test_ai_gem_mailbox as gems
import test_ai_passive_mailbox as passives
import test_ai_reservation_mailbox as reservation


class BudgetCoordinationTests(unittest.TestCase):
    def setUp(self):
        stats = {k: 100 for k in CORE}
        stats.update({k: 1 for k in GATES})
        stats.update(CharacterLevel=78, AIAssessmentPreservation=7,
                     AIAssessmentReferenceMet=1, AIResourceSkillCount=3,
                     AIResourceCalculatedCount=3, AIGemUnusedCount=0,
                     AIProgressionPointsUsed=101, AIProgressionPointCeiling=101,
                     AIProgressionPointHeadroom=0, LifeUnreserved=90,
                     LifeReserved=10, ManaUnreserved=50, ManaReserved=50)
        self.assessment = dict(version=1, kind="assessment", id="assessment-test",
                               league="Covens", generatedAt=1, status="ok", baseline=stats)
        self.item = dict(request=equipment.request(), report=equipment.report(), prices={})
        self.gem = dict(request=gems.request(), report=gems.report(), prices={"quality": 0.5})
        self.passive = dict(request=passives.request(), report=passives.report(), prices={"swap": 0})
        self.reservation = dict(request=reservation.request(), report=reservation.report(),
                                prices={"aura": 0, "efficiency": 0})

    def coordinate(self, *inputs, cap=3):
        return coordinate_budget(self.assessment, "Covens", 78, cap, list(inputs))

    def test_cross_engine_performance_and_value(self):
        result = self.coordinate(self.item, self.gem, self.passive, self.reservation)
        self.assertEqual(result["bestPerformance"]["id"], "a")
        self.assertEqual(result["bestPerformance"]["remaining"], 1)
        self.assertEqual(result["bestPaidValue"]["id"], "quality")
        self.assertEqual(result["bestPaidValue"]["perChaos"], 8)
        self.assertEqual(result["bestZeroCostEstimate"]["id"], "aura")
        self.assertIsNone(result["bestZeroCostEstimate"]["perChaos"])
        self.assertEqual(result["allocatedChaos"], 0)
        self.assertEqual(result["combinedGainKnown"], 0)
        self.assertEqual(result["dispatchAuthorized"], 0)
        self.assertTrue(all(r["marketConfirmed"] == r["recommendationEligible"] == 0 for r in result["rows"]))

    def test_unknown_price_and_explicit_zero_are_distinct(self):
        self.gem["prices"] = {}
        result = self.coordinate(self.gem)
        self.assertEqual(result["rows"][0]["classification"], "unknown_price")
        self.assertIsNone(result["rows"][0]["remaining"])
        self.assertEqual(result["retainCurrent"], 1)
        self.gem["prices"] = {"quality": 0}
        result = self.coordinate(self.gem)
        self.assertEqual(result["bestZeroCostEstimate"]["remaining"], 3)
        self.assertIsNone(result["bestPaidValue"])

    def test_over_budget_and_no_improvement(self):
        self.gem["prices"] = {"quality": 4}
        result = self.coordinate(self.gem, self.passive)
        rows = {r["id"]: r for r in result["rows"]}
        self.assertEqual(rows["quality"]["classification"], "over_budget")
        self.assertEqual(rows["quality"]["remaining"], -1)
        self.assertEqual(rows["swap"]["classification"], "not_validated_improvement")
        self.assertEqual(result["retainCurrent"], 1)

    def test_hypothetical_reservation_is_not_a_budget_upgrade(self):
        result = self.coordinate(self.reservation)
        rows = {r["id"]: r for r in result["rows"]}
        self.assertEqual(rows["efficiency"]["classification"], "not_validated_improvement")
        self.assertEqual(result["bestPerformance"]["id"], "aura")

    def test_no_price_override_or_duplicate_engines(self):
        self.item["prices"] = {"a": 0}
        with self.assertRaises(BridgeError):
            self.coordinate(self.item)
        self.item["prices"] = {}
        with self.assertRaises(BridgeError):
            self.coordinate(self.item, copy.deepcopy(self.item))
        self.gem["prices"] = {"nonexistent": 1}
        with self.assertRaises(BridgeError):
            self.coordinate(self.gem)

    def test_stale_or_different_baseline_blocked(self):
        self.assessment["generatedAt"] = 2
        with self.assertRaises(BridgeError):
            self.coordinate(self.item)
        self.assessment["generatedAt"] = 1
        self.assessment["baseline"]["Life"] = 110
        with self.assertRaises(BridgeError):
            self.coordinate(self.item)
        self.assessment["baseline"]["Life"] = 100
        self.assessment["baseline"]["AttributeRequirementsMet"] = 0
        with self.assertRaises(BridgeError):
            self.coordinate(self.item)

    def test_exact_currency_and_native_validation(self):
        for cost in (0.0000001, -1, True, float("nan")):
            self.gem["prices"] = {"quality": cost}
            with self.subTest(cost=cost), self.assertRaises(BridgeError):
                self.coordinate(self.gem)
        self.item["report"]["allocations"][0]["gain"] = 999
        with self.assertRaises(BridgeError):
            self.coordinate(self.item)

    def test_empty_and_manual_approval_boundary(self):
        result = self.coordinate()
        self.assertEqual(result["retainCurrent"], 1)
        self.assertIsNone(result["bestPerformance"])
        with self.assertRaises(BridgeError):
            self.coordinate(dict(request={"kind": "trade_search"}, report={}, prices={}))


if __name__ == "__main__":
    unittest.main()
