"""Focused session guard tests. No network, game or native calculations."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from ai_trade_approval import approve_manual_plan
from ai_trade_intake import manual_intake, MAX_INTAKE_BYTES
from ai_trade_mailbox import BridgeError, acquire_mailbox_lock


class TradeIntakeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.plan = {
            "version": 1, "kind": "trade_search", "id": "intake-test-01",
            "realm": "pc", "league": "Covens", "slot": "Ring 1",
            "expectedLevel": 78, "maxLevel": 78, "maxChaos": 10,
            "maxCandidates": 2, "currency": "chaos", "source": "manual",
            "minResistance": {},
        }
        self.args = ("Covens", 100, 10, 78)
        clock = patch("ai_trade_approval.time.time", return_value=1000)
        self.clock = clock.start()
        self.addCleanup(clock.stop)
        monotonic = patch("ai_trade_intake.time.monotonic", return_value=100)
        self.monotonic = monotonic.start()
        self.addCleanup(monotonic.stop)

    def approve(self, plan=None):
        plan = self.plan if plan is None else plan
        encoded = json.dumps(plan, sort_keys=True, separators=(",", ":"),
                             allow_nan=False).encode("utf-8")
        phrase = "APPROVE " + plan["id"] + " " + hashlib.sha256(encoded).hexdigest()
        with patch("builtins.input", return_value=phrase), patch("sys.stdout", new_callable=io.StringIO):
            approve_manual_plan(self.root, plan, *self.args)

    def intake(self, plan=None):
        return manual_intake(self.root, self.plan if plan is None else plan, *self.args)

    def test_approved_batch_once_and_detached(self):
        self.approve()
        rows = [{"test": {"amount": 1}}, {"test": {"amount": 2}}]
        with self.intake() as session:
            result = session.submit(rows)
            self.assertEqual(result, rows)
            rows[0]["test"]["amount"] = 99
            self.assertEqual(result[0]["test"]["amount"], 1)
            self.assertEqual(session.state, "completed")
            with self.assertRaises(BridgeError):
                session.submit([])
        with self.assertRaises(BridgeError):
            with self.intake():
                self.fail("Approval reused.")

    def test_missing_approval_and_empty_result(self):
        with self.assertRaises(BridgeError):
            with self.intake():
                self.fail("Unapproved intake.")
        self.approve()
        with self.intake() as session:
            self.assertEqual(session.submit([]), [])
            self.assertEqual(session.state, "completed")

    def test_cancel_and_context_exit(self):
        self.approve()
        with self.intake() as session:
            session.cancel()
            self.assertEqual(session.state, "cancelled")
            with self.assertRaises(BridgeError):
                session.submit([])
        another = {**self.plan, "id": "second"}
        self.approve(another)
        with self.intake(another) as session:
            pass
        self.assertEqual(session.state, "cancelled")

    def test_expiry_and_clock_rollback(self):
        for index, (wall, mono) in enumerate(((1300, 100), (1000, 400), (999, 100))):
            self.clock.return_value = 1000
            self.monotonic.return_value = 100
            plan = {**self.plan, "id": "expiry-" + str(index)}
            self.approve(plan)
            with self.intake(plan) as session:
                self.clock.return_value = wall
                self.monotonic.return_value = mono
                with self.assertRaises(BridgeError):
                    session.submit([])
                self.assertEqual(session.state, "expired")

    def test_invalid_batches_fail_terminally(self):
        batches = ([{}, {}, {}], {}, [1], [{"value": float("nan")}],
                   [{"value": "x" * MAX_INTAKE_BYTES}], [{"value": object()}])
        for index, rows in enumerate(batches):
            plan = {**self.plan, "id": "invalid-" + str(index)}
            self.approve(plan)
            with self.subTest(index=index), self.intake(plan) as session:
                with self.assertRaises(BridgeError):
                    session.submit(rows)
                self.assertEqual(session.state, "failed")
                with self.assertRaises(BridgeError):
                    session.submit([])

    def test_busy_does_not_consume_other_approval(self):
        other = {**self.plan, "id": "second"}
        self.approve()
        self.approve(other)
        with self.intake():
            with self.assertRaises(BridgeError):
                with self.intake(other):
                    self.fail("Concurrent intake started.")
        with self.intake(other) as session:
            self.assertEqual(session.submit([]), [])

    def test_existing_mailbox_lock_is_independent(self):
        self.approve()
        with acquire_mailbox_lock(self.root):
            with self.intake() as session:
                self.assertEqual(session.submit([]), [])

    def test_concurrent_submissions_only_one_wins(self):
        self.approve()
        with self.intake() as session:
            def submit(_):
                try:
                    session.submit([])
                    return True
                except BridgeError:
                    return False
            with ThreadPoolExecutor(max_workers=2) as pool:
                self.assertEqual(sum(pool.map(submit, range(2))), 1)

    def test_exception_releases_lock_without_replay(self):
        self.approve()
        with self.assertRaises(RuntimeError):
            with self.intake() as session:
                raise RuntimeError("test")
        self.assertEqual(session.state, "cancelled")
        with self.assertRaises(BridgeError):
            with self.intake():
                self.fail("Approval reused.")
        another = {**self.plan, "id": "new-request"}
        self.approve(another)
        with self.intake(another) as session:
            self.assertEqual(session.submit([]), [])


if __name__ == "__main__":
    unittest.main()
