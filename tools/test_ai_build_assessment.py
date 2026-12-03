import copy
import unittest

from ai_build_assessment import CORE, GATES, priorities
from ai_trade_mailbox import BridgeError, validate_request, validate_report


class BuildAssessmentTests(unittest.TestCase):
    def setUp(self):
        self.job = {"version": 1, "kind": "assessment", "id": "assessment-test",
                    "league": "Covens", "expectedLevel": 78}
        self.stats = {key: 100 for key in CORE}
        self.stats.update({key: 1 for key in GATES})
        self.stats.update(CharacterLevel=78, AIAssessmentPreservation=7,
                          AIAssessmentReferenceMet=1, AIResourceSkillCount=11,
                          AIResourceCalculatedCount=11, AIGemUnusedCount=0,
                          AIProgressionPointsUsed=100, AIProgressionPointCeiling=100,
                          AIProgressionPointHeadroom=0)
        self.report = {"version": 1, "kind": "assessment", "id": self.job["id"],
                       "league": "Covens", "generatedAt": 1800000000,
                       "status": "ok", "baseline": self.stats}

    def test_request_scope(self):
        self.assertEqual(validate_request(self.job, "Covens", 78, 10), self.job)
        for update in ({"expectedLevel": 79}, {"expectedLevel": True},
                       {"league": "other"}, {"maxChaos": 10}, {"id": "../bad"}):
            with self.subTest(update=update), self.assertRaises(BridgeError):
                validate_request(dict(self.job, **update), "Covens", 78, 10)

    def test_healthy_build_still_has_optimisation_work(self):
        result = validate_report(self.report, self.job)["assessment"]
        self.assertEqual(result["repairCount"], 0)
        self.assertEqual(result["verifyCount"], 0)
        self.assertEqual([x["code"] for x in result["priorities"]],
                         ["evaluate_equipment", "evaluate_passives", "evaluate_gems"])
        self.assertEqual(result["recommendationEligible"], 0)
        self.assertEqual(result["marketConfirmed"], 0)

    def test_repair_before_unknown_and_advisory(self):
        self.stats.update(AttributeRequirementsMet=0, AIGemResourceStatus=-1,
                          ChaosResistanceCapMet=0, ChaosResist=-20,
                          MissingChaosResist=95, AIGemUnusedCount=2)
        rows = priorities(self.stats)["priorities"]
        self.assertEqual([x["code"] for x in rows[:4]],
                         ["attributes", "resource_stress", "chaos_resistance", "unused_supports"])
        self.assertEqual([x["tier"] for x in rows[:4]], ["repair", "verify", "review", "review"])

    def test_missing_coverage_and_passive_headroom(self):
        self.stats.pop("AIResourceCalculatedCount")
        self.stats.update(AIProgressionPointCeiling=103, AIProgressionPointHeadroom=3)
        rows = {row["code"]: row for row in validate_report(self.report, self.job)["assessment"]["priorities"]}
        self.assertEqual(rows["skill_coverage"]["tier"], "verify")
        self.assertEqual(rows["point_headroom_upper_bound"]["tier"], "review")
        self.assertEqual(rows["point_headroom_upper_bound"]["evidence"]["AIProgressionPointHeadroom"], 3)

    def test_untrusted_or_unpreserved_reports(self):
        for update in ({"AIAssessmentPreservation": 6}, {"AIAssessmentReferenceMet": 0},
                       {"CharacterLevel": 79}, {"Life": float("nan")},
                       {"AIGemResourceStatus": True}, {"AIResourceCalculatedCount": 12},
                       {"AIProgressionPointHeadroom": 4}, {"itemText": "unexpected"}):
            report = copy.deepcopy(self.report)
            report["baseline"].update(update)
            with self.subTest(update=update), self.assertRaises(BridgeError):
                validate_report(report, self.job)
        report = copy.deepcopy(self.report)
        report["assessment"] = {"priorities": []}
        with self.assertRaises(BridgeError):
            validate_report(report, self.job)

    def test_bounded_error(self):
        report = {k: v for k, v in self.report.items() if k != "baseline"}
        report.update(status="error", reason="offline calculation unavailable")
        self.assertEqual(validate_report(report, self.job), report)
        report["assessment"] = {}
        with self.assertRaises(BridgeError):
            validate_report(report, self.job)


if __name__ == "__main__":
    unittest.main()
