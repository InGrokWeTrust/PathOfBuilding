"""Offline combination mailbox schema tests; no GitHub or PoE access."""
import copy
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import ai_trade_mailbox as mailbox


def request():
    return {
        "version": 1, "kind": "combination", "id": "combo-test", "league": "Covens",
        "maxChaos": 3, "combinations": [
            {"id": "current", "items": [
                {"slot": "Amulet", "equipped": True, "amount": 0},
                {"slot": "Ring 1", "equipped": True, "amount": 0},
            ]},
            {"id": "proposed", "items": [
                {"slot": "Amulet", "itemText": "Rarity: RARE\nTest\nAmber Amulet", "amount": 1},
                {"slot": "Ring 1", "itemText": "Rarity: RARE\nTest\nCoral Ring", "amount": 2},
            ]},
        ],
    }


def report():
    return {
        "version": 1, "kind": "combination", "id": "combo-test", "league": "Covens",
        "generatedAt": 1, "status": "ok",
        "baseline": {"CharacterLevel": 78, "AICombinationEquipmentUnchanged": 1},
        "combinations": [
            {"id": "current", "amount": 0, "status": "evaluated", "score": 2.5,
             "validationRank": 2, "stats": {"AIResourceScenarioRank": 2}},
            {"id": "proposed", "amount": 3, "status": "rejected", "reason": "combination unavailable"},
        ],
    }


class CombinationMailboxTests(unittest.TestCase):
    def validate(self, job):
        return mailbox.validate_request(job, "Covens", 75, 3)

    def test_valid_request(self):
        job = request()
        self.assertEqual(self.validate(job), job)

    def test_budget_bounds(self):
        job = request()
        job["maxChaos"] = 4
        with self.assertRaises(mailbox.BridgeError):
            self.validate(job)
        job = request()
        job["combinations"][1]["items"][0]["amount"] = 2
        with self.assertRaises(mailbox.BridgeError):
            self.validate(job)

    def test_duplicate_ids_and_slots(self):
        job = request()
        job["combinations"][1]["id"] = "current"
        with self.assertRaises(mailbox.BridgeError):
            self.validate(job)
        job = request()
        job["combinations"][0]["items"][1]["slot"] = "Amulet"
        with self.assertRaises(mailbox.BridgeError):
            self.validate(job)

    def test_bad_item_fields_and_cost(self):
        for field, value in (("amount", True), ("amount", float("nan")),
                             ("equipped", False), ("slot", "Flask 1")):
            job = request()
            job["combinations"][0]["items"][0][field] = value
            with self.subTest(field=field, value=value), self.assertRaises(mailbox.BridgeError):
                self.validate(job)
        job = request()
        job["combinations"][1]["items"][0]["itemText"] = "\x00"
        with self.assertRaises(mailbox.BridgeError):
            self.validate(job)

    def test_bounds(self):
        job = request()
        job["combinations"] = [{"id": str(i), "items": copy.deepcopy(job["combinations"][0]["items"])}
                               for i in range(9)]
        with self.assertRaises(mailbox.BridgeError):
            self.validate(job)
        job = request()
        job["combinations"][0]["items"].pop()
        with self.assertRaises(mailbox.BridgeError):
            self.validate(job)

    def test_valid_report(self):
        result = report()
        self.assertEqual(mailbox.validate_report(result, request()), result)

    def test_report_id_price_and_preservation(self):
        for field, value in (("id", "unknown"), ("amount", 1)):
            result = report()
            result["combinations"][0][field] = value
            with self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(result, request())
        result = report()
        result["baseline"]["AICombinationEquipmentUnchanged"] = 0
        with self.assertRaises(mailbox.BridgeError):
            mailbox.validate_report(result, request())

    def test_report_rank_order(self):
        result = report()
        result["combinations"].reverse()
        with self.assertRaises(mailbox.BridgeError):
            mailbox.validate_report(result, request())
        result = report()
        result["combinations"][1] = {
            "id": "proposed", "amount": 3, "status": "evaluated", "score": 3,
            "validationRank": 2, "stats": {"AIResourceScenarioRank": 2},
        }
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


if __name__ == "__main__":
    unittest.main()
