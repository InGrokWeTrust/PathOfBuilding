"""Bounded budget mailbox regression tests. No game, GitHub or trade calls."""
import copy
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import ai_trade_mailbox as mailbox


def offer(key="a", slot="Amulet", amount=2):
    row = {"id": key, "slot": slot, "currency": "chaos",
           "itemText": "Rarity: RARE\nFixture\nAmber Amulet", "amount": amount}
    if amount is None:
        row["currency"] = "unknown"
        del row["amount"]
    return row


def request():
    return {"version": 1, "kind": "budget", "id": "budget-test", "league": "Covens",
            "expectedLevel": 78, "maxChaos": 3, "offers": [offer()]}


def row(key, rank, classification, validation, eligible, **extra):
    return dict(id=key, rank=rank, classification=classification, validation=validation,
                eligible=eligible, marketConfirmed=0, **extra)


def report():
    stats = {k: 1 for k in mailbox.BUDGET_HARD}
    stats.update(CombinedDPS=100, TotalEHP=100, Life=150,
                 AIBudgetPreservationMet=1, AIBudgetAffordable=1, AIBudgetReferenceMet=1,
                 AIBudgetScoreKnown=1, AIBudgetWeightedGain=10, AIBudgetValidationStatus=1,
                 AIBudgetCompatibilityMet=1, AIBudgetResourceMet=1, AIGemResourceStatus=1,
                 AIGemResourceActivationMet=1, AIGemResourceReservationMet=1,
                 AIResourceManaComplete=1, AIResourceLifeComplete=1, AIResourceSkillCount=3,
                 AIResourceCalculatedCount=3, AIGemResourceLifeBurstMargin=100,
                 AIManaFullPoolBurstMargin=10, AIManaAllRatesCombatMargin=2,
                 AIRecoveryLifeAllRatesCombatMargin=5)
    return {"version": 1, "kind": "budget", "id": "budget-test", "league": "Covens",
            "generatedAt": 1, "status": "ok", "maxChaos": 3, "best": "a",
            "baseline": {"CharacterLevel": 78, "CombinedDPS": 100, "TotalEHP": 100, "Life": 100,
                         "AIBudgetPreservationCategories": 7, "AIBudgetPreservationMet": 1,
                         "AIBudgetReferenceMet": 1},
            "allocations": [row("a", 1, "validated_scenario", 1, 1, cost=2, remaining=1, gain=10,
                                perChaos=5, stats=stats),
                            row("current", 2, "retain_current", 1, 0, cost=0, remaining=3, gain=0)],
            "marginal": [{"from": "current", "to": "a", "added": "a", "cost": 2,
                          "remaining": 1, "known": 1, "validated": 1, "gain": 10,
                          "perChaos": 5, "returnStatus": 1, "standaloneGain": 10,
                          "interaction": 0, "interactionStatus": 0}],
            "rawFrontier": ["current", "a"], "validatedFrontier": ["current", "a"]}


class BudgetMailboxTests(unittest.TestCase):
    def validate(self, job):
        return mailbox.validate_request(job, "Covens", 75, 3)

    def test_valid_request(self):
        job = request()
        self.assertEqual(self.validate(job), job)
        job["offers"] += [offer("b", "Amulet", None), offer("c", "Belt", 5)]
        self.assertEqual(self.validate(job), job)

    def test_request_bounds(self):
        for key, value in (("version", True), ("league", "Other"), ("id", "../bad"),
                           ("expectedLevel", 0), ("maxChaos", 4), ("maxChaos", 1.5),
                           ("offers", []), ("offers", [offer()] * 4), ("extra", True)):
            job = request()
            job[key] = value
            with self.subTest(key=key, value=value), self.assertRaises(mailbox.BridgeError):
                self.validate(job)

    def test_invalid_offer(self):
        for key, value in (("amount", True), ("amount", 0), ("amount", 0.0000001),
                           ("amount", float("nan")), ("amount", float("inf")),
                           ("currency", "divine"), ("id", "current"), ("id", "a+b"),
                           ("slot", "Flask 1"), ("itemText", "\x00"), ("itemText", "é" * 2049),
                           ("equipped", True)):
            job = request()
            job["offers"][0][key] = value
            with self.subTest(key=key, value=value), self.assertRaises(mailbox.BridgeError):
                self.validate(job)
        job = request()
        job["offers"].append(offer())
        with self.assertRaises(mailbox.BridgeError):
            self.validate(job)
        job = request()
        job["offers"][0]["currency"] = "unknown"
        with self.assertRaises(mailbox.BridgeError):
            self.validate(job)

    def test_exact_plan_and_exclusions(self):
        job = request()
        job["maxChaos"] = 1
        job["offers"] = [offer("a", "Amulet", 0.33), offer("b", "Belt", 0.56),
                         offer("c", "Ring 1", 0.11)]
        plans, excluded = mailbox.budget_expected(self.validate(job))
        self.assertEqual(len(plans), 7)
        self.assertEqual(plans["a+b+c"], (("a", "b", "c"), 1000000))
        self.assertEqual(excluded, {})
        job["offers"][2]["slot"] = "Amulet"
        plans, excluded = mailbox.budget_expected(self.validate(job))
        self.assertEqual(excluded["a+c"], ("slot_conflict", None))
        self.assertEqual(excluded["a+b+c"], ("slot_conflict", None))
        job["offers"] = [offer("a", "Amulet", 0.6), offer("b", "Belt", 0.6),
                         offer("c", "Ring 1", None)]
        _, excluded = mailbox.budget_expected(self.validate(job))
        self.assertEqual(excluded, {"c": ("unknown_price", None), "a+b": ("over_budget", 1.2)})

    def test_valid_report(self):
        result = report()
        self.assertEqual(mailbox.validate_report(result, request()), result)

    def test_error_report(self):
        result = {k: report()[k] for k in ("version", "kind", "id", "league", "generatedAt")}
        result.update(status="error", reason="offline calculation unavailable")
        self.assertEqual(mailbox.validate_report(result, request()), result)
        result["allocations"] = []
        with self.assertRaises(mailbox.BridgeError):
            mailbox.validate_report(result, request())

    def test_report_identity_preservation_and_cost(self):
        for section, key, value in (("root", "id", "other"), ("root", "maxChaos", 4),
                                    ("baseline", "AIBudgetPreservationMet", 0),
                                    ("baseline", "CharacterLevel", 79),
                                    ("row", "cost", 1), ("row", "remaining", 2),
                                    ("row", "marketConfirmed", 1), ("row", "gain", 20),
                                    ("row", "perChaos", 9), ("row", "rank", 2),
                                    ("row", "itemText", "leak")):
            result = report()
            target = {"root": result, "baseline": result["baseline"], "row": result["allocations"][0]}[section]
            target[key] = value
            with self.subTest(section=section, key=key), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(result, request())

    def test_invalid_native_evidence(self):
        for key, value in (("AISocketRequirementsMet", 0), ("AIBudgetPreservationMet", 0),
                           ("AIManaAllRatesCombatMargin", -1), ("AIResourceCalculatedCount", 2),
                           ("AIBudgetWeightedGain", 11), ("Life", 160),
                           ("AIBudgetItemsMet", True), ("AIGemResourceStatus", -1)):
            result = report()
            result["allocations"][0]["stats"][key] = value
            with self.subTest(key=key), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(result, request())

    def test_marginal_frontier_and_rank_protection(self):
        for key, value in (("cost", 1), ("gain", 11), ("validated", 0), ("interaction", 1),
                           ("from", "a"), ("returnStatus", -1)):
            result = report()
            result["marginal"][0][key] = value
            with self.subTest(key=key), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(result, request())
        for key, value in (("rawFrontier", ["a"]), ("validatedFrontier", ["current"]),
                           ("best", "current"), ("marginal", [])):
            result = report()
            result[key] = value
            with self.subTest(key=key), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(result, request())

    def test_unknown_and_excluded_rows(self):
        job = request()
        job["offers"] += [offer("b", "Belt", None), offer("c", "Ring 1", 4)]
        result = report()
        result["allocations"] += [row("c", 3, "over_budget", -1, 0, cost=4),
                                  row("b", 4, "unknown_price", -1, 0)]
        self.assertEqual(mailbox.validate_report(result, job), result)
        result = report()
        result["best"] = "current"
        result["allocations"] = [row("current", 1, "retain_current", 1, 0, cost=0, remaining=3, gain=0),
                                 row("a", 2, "unverified", -1, 0, cost=2, remaining=1)]
        result["marginal"] = [{"from": "current", "to": "a", "added": "a", "cost": 2,
                               "remaining": 1, "known": 0, "validated": 0}]
        result["rawFrontier"] = result["validatedFrontier"] = ["current"]
        self.assertEqual(mailbox.validate_report(result, request()), result)
        result["allocations"][1]["eligible"] = 1
        with self.assertRaises(mailbox.BridgeError):
            mailbox.validate_report(result, request())

    def test_cycle_requires_opt_in_and_stages(self):
        job = request()
        args = SimpleNamespace(league="Covens", level=75, max_chaos=3)
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(mailbox, "verify_private", return_value="main"), \
                patch.object(mailbox, "read_remote", side_effect=lambda path, *_: job if path == "request.json" else None), \
                patch.object(mailbox, "api", side_effect=AssertionError("unexpected network call")):
            root = Path(tmp)
            self.assertIn("paused", mailbox.cycle(root, args))
            self.assertFalse((root / "request.json").exists())
            (root / "auto-analysis.enabled").touch()
            self.assertIn("staged", mailbox.cycle(root, args))
            self.assertEqual(mailbox.read_local(root / "request.json", mailbox.MAX_REQUEST), job)

    def test_cycle_upload_validated_result(self):
        job = request()
        args = SimpleNamespace(league="Covens", level=75, max_chaos=3)
        with tempfile.TemporaryDirectory() as tmp, \
                patch.object(mailbox, "verify_private", return_value="main"), \
                patch.object(mailbox, "read_remote", side_effect=lambda path, *_: job if path == "request.json" else None), \
                patch.object(mailbox, "api") as api:
            root = Path(tmp)
            (root / "auto-analysis.enabled").touch()
            result = report()
            mailbox.atomic_write(root / "result-budget-test.json", result)
            self.assertIn("Returned result", mailbox.cycle(root, args))
            api.assert_called_once()
            api.reset_mock()
            result["best"] = "current"
            mailbox.atomic_write(root / "result-budget-test.json", result)
            with self.assertRaises(mailbox.BridgeError):
                mailbox.cycle(root, args)
            api.assert_not_called()


if __name__ == "__main__":
    unittest.main()
