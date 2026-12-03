"""Focused offline tests for the Stage 4.1 plan, not a trade integration test."""
import unittest

from ai_trade_mailbox import BridgeError, validate_request
from ai_trade_search import validate_trade_search_plan


class TradeSearchPlanTests(unittest.TestCase):
    def plan(self, **changes):
        plan = {
            "version": 1, "kind": "trade_search", "id": "offline-plan-01",
            "realm": "pc", "league": "Covens", "slot": "Ring 1",
            "expectedLevel": 78, "maxLevel": 78, "maxChaos": 10,
            "maxCandidates": 10, "currency": "chaos", "source": "manual",
            "minResistance": {"fire": 30, "chaos": 0},
        }
        plan.update(changes)
        return plan

    def validate(self, plan, league="Covens", level=100, budget=10):
        return validate_trade_search_plan(plan, league, level, budget)

    def test_valid_plan_and_lower_bounds(self):
        for plan in (self.plan(), self.plan(maxChaos=1, maxCandidates=1,
                                          maxLevel=1, minResistance={})):
            with self.subTest(plan=plan):
                self.assertEqual(self.validate(plan), plan)

    def test_exact_fields_and_version(self):
        for plan in (self.plan(version=True), self.plan(version=2),
                     self.plan(kind="analysis"), self.plan(approved=True),
                     self.plan(url="https://example.invalid"),
                     self.plan(includeCorrupted=True), self.plan(includeMirrored=True)):
            with self.subTest(plan=plan), self.assertRaises(BridgeError):
                self.validate(plan)
        for key in self.plan():
            plan = self.plan()
            del plan[key]
            with self.subTest(missing=key), self.assertRaises(BridgeError):
                self.validate(plan)

    def test_identity_scope_and_manual_only(self):
        for changes in ({"id": "../bad"}, {"id": "x"*65}, {"id": ""},
                        {"realm": "xbox"}, {"league": "Other"},
                        {"slot": "Weapon 1"}, {"slot": ["Ring 1"]},
                        {"source": "api"}, {"source": "automatic"},
                        {"currency": "divine"}):
            with self.subTest(changes=changes), self.assertRaises(BridgeError):
                self.validate(self.plan(**changes))

    def test_budget_limits(self):
        for value in (0, 11, True, 1.5, float("nan")):
            with self.subTest(value=value), self.assertRaises(BridgeError):
                self.validate(self.plan(maxChaos=value), budget=100)
        with self.assertRaises(BridgeError):
            self.validate(self.plan(), budget=9)
        self.assertEqual(self.validate(self.plan(maxChaos=9), budget=9)["maxChaos"], 9)

    def test_level_and_candidate_limits(self):
        for changes in ({"expectedLevel": 101}, {"expectedLevel": True},
                        {"expectedLevel": 0}, {"maxLevel": 79},
                        {"maxLevel": 0}, {"maxLevel": 78.0},
                        {"maxCandidates": 11}, {"maxCandidates": 0},
                        {"maxCandidates": True}, {"maxCandidates": 2.5}):
            with self.subTest(changes=changes), self.assertRaises(BridgeError):
                self.validate(self.plan(**changes))
        with self.assertRaises(BridgeError):
            self.validate(self.plan(), level=77)

    def test_filter_and_local_approval_limits(self):
        for value in ({"unknown": 5}, {"fire": -1}, {"cold": 201},
                      {"lightning": True}, {"chaos": 1.5}, [], None):
            with self.subTest(value=value), self.assertRaises(BridgeError):
                self.validate(self.plan(minResistance=value))
        for level, budget in ((True, 10), (101, 10), (100, 0), (100, True)):
            with self.subTest(level=level, budget=budget), self.assertRaises(BridgeError):
                self.validate(self.plan(), level=level, budget=budget)

    def test_serialized_size_limit(self):
        league = "x" * 16384
        with self.assertRaises(BridgeError):
            self.validate(self.plan(league=league), league=league)

    def test_valid_plan_cannot_enter_existing_mailbox(self):
        plan = self.validate(self.plan())
        with self.assertRaises(BridgeError):
            validate_request(plan, "Covens", 100, 10)


if __name__ == "__main__":
    unittest.main()
