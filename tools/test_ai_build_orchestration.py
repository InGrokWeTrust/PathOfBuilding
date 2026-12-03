import copy
import unittest

from ai_build_assessment import CORE, GATES, validate_report
from ai_build_orchestration import build_plan
from ai_trade_mailbox import BridgeError


class BuildOrchestrationTests(unittest.TestCase):
    def setUp(self):
        self.job = dict(version=1, kind="assessment", id="test-assessment",
                        league="Covens", expectedLevel=78)
        self.stats = {k: 100 for k in CORE}
        self.stats.update({k: 1 for k in GATES})
        self.stats.update(CharacterLevel=78, AIAssessmentPreservation=7,
                          AIAssessmentReferenceMet=1, AIResourceSkillCount=11,
                          AIResourceCalculatedCount=11, AIGemUnusedCount=1,
                          ChaosResistanceCapMet=0, ChaosResist=-41,
                          AIProgressionPointsUsed=101, AIProgressionPointCeiling=101,
                          AIProgressionPointHeadroom=0)
        self.report = dict(version=1, kind="assessment", id=self.job["id"],
                           league="Covens", generatedAt=1800000000,
                           status="ok", baseline=self.stats)
        self.inputs = {
            "equipment": {"slot": "Amulet", "maxChaos": 10, "maxCandidates": 2},
            "passives": {"confirmedFree": 0, "refundBudget": 1,
                         "candidates": [{"id": "swap", "add": [123], "remove": [456]}]},
            "gems": {"candidates": [{"id": "level", "groupIndex": 1, "changes": [{
                "gemIndex": 1, "expectedGemId": "Metadata/Items/Gems/SkillGemSunder",
                "expectedLevel": 18, "expectedQuality": 0,
                "gemId": "Metadata/Items/Gems/SkillGemSunder", "level": 19, "quality": 0}]}]},
            "resources": {"candidates": [{"id": "efficiency", "changes": [],
                                         "efficiency": {"scope": "Mana", "delta": 10}}]},
        }

    def plan(self, inputs=None):
        return build_plan(self.report, "Covens", 78, 10, inputs)

    def test_priority_order_and_missing_inputs(self):
        p = self.plan()
        self.assertEqual([t["domain"] for t in p["tasks"]], ["equipment", "gems", "passives"])
        self.assertEqual(p["tasks"][0]["reasons"], ["chaos_resistance", "evaluate_equipment"])
        self.assertTrue(all(t["state"] == "input_required" and t["request"] is None for t in p["tasks"]))
        self.assertEqual(p["dispatchAuthorized"], 0)
        self.assertEqual(p["recommendationEligible"], 0)

    def test_existing_engine_contracts(self):
        original = copy.deepcopy(self.inputs)
        tasks = {t["domain"]: t for t in self.plan(self.inputs)["tasks"]}
        trade = tasks["equipment"]
        self.assertEqual(trade["state"], "approval_required")
        self.assertEqual(trade["requiresLocalApproval"], 1)
        self.assertEqual(trade["request"]["source"], "manual")
        self.assertEqual(trade["request"]["minResistance"], {})
        self.assertEqual(trade["request"]["maxLevel"], 78)
        self.assertEqual(tasks["passives"]["request"]["expectedPointsUsed"], 101)
        self.assertEqual(tasks["gems"]["request"]["kind"], "gem")
        self.assertEqual(tasks["resources"]["request"]["kind"], "reservation")
        self.assertTrue(all(tasks[d]["state"] == "prepared_offline"
                            for d in ("gems", "passives", "resources")))
        self.assertEqual(len({t["request"]["id"] for t in tasks.values()}), 4)
        self.assertEqual(self.inputs, original)

    def test_deterministic_binding(self):
        a = self.plan(self.inputs)
        self.assertEqual(a, self.plan(copy.deepcopy(self.inputs)))
        self.inputs["equipment"]["maxChaos"] = 9
        b = self.plan(self.inputs)
        self.assertNotEqual(a["tasks"][0]["request"]["id"], b["tasks"][0]["request"]["id"])
        self.stats["Life"] += 1
        c = self.plan(self.inputs)
        self.assertNotEqual(b["referenceDigest"], c["referenceDigest"])
        self.assertNotEqual(b["tasks"][0]["request"]["id"], c["tasks"][0]["request"]["id"])

    def test_reference_failure_and_unknown_block_dispatch(self):
        for gate in (0, -1):
            self.stats["AttributeRequirementsMet"] = gate
            p = self.plan(self.inputs)
            self.assertEqual(p["referenceBlocked"], 1)
            self.assertTrue(all(t["state"] == "reference_blocked" and t["request"] is None for t in p["tasks"]))

    def test_local_limits_and_no_implicit_points(self):
        for domain, field, value in (("equipment", "maxChaos", 11),
                                      ("equipment", "slot", "Helmet"),
                                      ("equipment", "maxCandidates", 11),
                                      ("passives", "confirmedFree", 1),
                                      ("passives", "refundBudget", 7)):
            inputs = copy.deepcopy(self.inputs)
            inputs[domain][field] = value
            with self.subTest(domain=domain, field=field), self.assertRaises(BridgeError):
                self.plan(inputs)
        with self.assertRaises(BridgeError):
            build_plan(self.report, "Covens", 77, 10)

    def test_reject_unknown_and_injected_fields(self):
        for inputs in ({"trade_search": {}}, {"equipment": dict(self.inputs["equipment"], source="api")},
                       {"gems": {"candidates": []}}, {"resources": {"candidates": [], "execute": True}}):
            with self.subTest(inputs=inputs), self.assertRaises(BridgeError):
                self.plan(inputs)

    def test_recompute_assessment_and_require_preservation(self):
        published = validate_report(self.report, self.job)
        self.assertEqual(build_plan(published, "Covens", 78, 10), self.plan())
        published["orchestration"] = self.plan()
        self.assertEqual(build_plan(published, "Covens", 78, 10, self.inputs), self.plan(self.inputs))
        published["orchestration"]["dispatchAuthorized"] = 1
        with self.assertRaises(BridgeError):
            build_plan(published, "Covens", 78, 10)
        published["orchestration"] = self.plan()
        published["assessment"]["priorities"] = []
        with self.assertRaises(BridgeError):
            build_plan(published, "Covens", 78, 10)
        self.stats["AIAssessmentPreservation"] = 6
        with self.assertRaises(BridgeError):
            self.plan()


if __name__ == "__main__":
    unittest.main()
