"""Focused tests for local consent only. No network or native PoB calls."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from ai_trade_approval import approve_manual_plan, consume_manual_approval
from ai_trade_mailbox import BridgeError


class TradeApprovalTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.plan = {
            "version": 1, "kind": "trade_search", "id": "approval-test-01",
            "realm": "pc", "league": "Covens", "slot": "Ring 1",
            "expectedLevel": 78, "maxLevel": 78, "maxChaos": 10,
            "maxCandidates": 10, "currency": "chaos", "source": "manual",
            "minResistance": {"fire": 30, "chaos": 0},
        }
        self.args = ("Covens", 100, 10, 78)
        clock = patch("ai_trade_approval.time.time", return_value=1000)
        self.clock = clock.start()
        self.addCleanup(clock.stop)
        stdout = patch("sys.stdout", new_callable=io.StringIO)
        stdout.start()
        self.addCleanup(stdout.stop)

    def phrase(self):
        raw = json.dumps(self.plan, sort_keys=True, separators=(",", ":"),
                         allow_nan=False).encode("utf-8")
        return "APPROVE " + self.plan["id"] + " " + hashlib.sha256(raw).hexdigest()

    def approve(self):
        with patch("builtins.input", return_value=self.phrase()):
            return approve_manual_plan(self.root, self.plan, *self.args)

    def consume(self, plan=None, args=None):
        return consume_manual_approval(self.root, self.plan if plan is None else plan,
                                       *(self.args if args is None else args))

    def test_explicit_consent_and_single_use(self):
        receipt = self.approve()
        self.assertEqual(receipt["expiresAt"] - receipt["issuedAt"], 300)
        self.assertEqual(self.consume(), receipt)
        with self.assertRaises(BridgeError):
            self.consume()
        with self.assertRaises(BridgeError):
            self.approve()

    def test_missing_declined_and_cancelled_approval(self):
        with self.assertRaises(BridgeError):
            self.consume()
        for response in ("", "yes", "APPROVE approval-test-01"):
            with patch("builtins.input", return_value=response), self.assertRaises(BridgeError):
                approve_manual_plan(self.root, self.plan, *self.args)
        with patch("builtins.input", side_effect=EOFError), self.assertRaises(BridgeError):
            approve_manual_plan(self.root, self.plan, *self.args)
        self.assertEqual(list((self.root / "trade-approvals").iterdir()), [])

    def test_changed_plan_cannot_use_approval(self):
        receipt = self.approve()
        for change in ({"slot": "Ring 2"}, {"maxChaos": 9}, {"maxCandidates": 5},
                       {"minResistance": {"fire": 31}}, {"maxLevel": 77},
                       {"id": "new-id"}):
            with self.subTest(change=change), self.assertRaises(BridgeError):
                self.consume({**self.plan, **change})
        self.assertEqual(self.consume(), receipt)

    def test_expiry_and_clock_rollback(self):
        self.approve()
        for timestamp in (999, 1300, 1301):
            self.clock.return_value = timestamp
            with self.subTest(timestamp=timestamp), self.assertRaises(BridgeError):
                self.consume()
        with self.assertRaises(BridgeError):
            self.approve()

    def test_local_context_rechecked(self):
        self.approve()
        for args in (("Other", 100, 10, 78), ("Covens", 77, 10, 78),
                     ("Covens", 100, 9, 78), ("Covens", 100, 10, 79)):
            with self.subTest(args=args), self.assertRaises(BridgeError):
                self.consume(args=args)
        self.assertEqual(self.consume()["id"], self.plan["id"])

    def test_mutation_during_confirmation(self):
        phrase = self.phrase()

        def edit(_):
            self.plan["maxChaos"] = 9
            return phrase

        with patch("builtins.input", side_effect=edit), self.assertRaises(BridgeError):
            approve_manual_plan(self.root, self.plan, *self.args)
        with self.assertRaises(BridgeError):
            self.consume()

    def test_corrupt_receipt_fails_closed(self):
        self.approve()
        path = self.root / "trade-approvals" / (self.plan["id"] + ".approved.json")
        path.write_text("{", encoding="utf-8")
        with self.assertRaises(BridgeError):
            self.consume()
        with self.assertRaises(BridgeError):
            self.approve()

    def test_concurrent_claims_only_one_wins(self):
        self.approve()

        def claim(_):
            try:
                self.consume()
                return True
            except BridgeError:
                return False

        with ThreadPoolExecutor(max_workers=2) as pool:
            self.assertEqual(sum(pool.map(claim, range(2))), 1)


if __name__ == "__main__":
    unittest.main()
