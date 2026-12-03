"""Regression checks for bounded offline bridge health telemetry."""
import json
import os
import tempfile
import time
import unittest
from pathlib import Path

from ai_bridge_health import snapshot


class BridgeHealthTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.now = int(time.time())

    def report(self, kind, message, *, stale=False, result=False):
        request = self.root / "request.json"
        request.write_text(json.dumps({"kind": kind, "id": "health-fixture"}), encoding="utf-8")
        os.utime(request, (self.now - 10, self.now - 10))
        status = self.root / "analysis-status.txt"
        status.write_text("2026-12-02 12:00:00 " + message, encoding="utf-8")
        stamp = self.now - (60 if stale else 5)
        os.utime(status, (stamp, stamp))
        if result:
            (self.root / "result-health-fixture.json").write_text("{}", encoding="utf-8")
        return snapshot(self.root, "a" * 40, "returned" if result else "staged", 0)

    def test_offline_kinds_report_returned_result(self):
        for kind in ("analysis", "combination", "passive", "gem", "reservation", "budget", "progression"):
            with self.subTest(kind=kind):
                report = self.report(kind, "Result exists: health-fixture", result=True)
                self.assertEqual(report["pobState"], "result_exists")
                self.assertTrue(report["localResultExists"])
                self.assertEqual(report["mailboxState"], "returned")
                self.assertIsNotNone(report["analysisPollAgeSeconds"])
                self.assertEqual(report["analysisPollFreshness"], "recent")

    def test_invalid_gem_request_is_bounded(self):
        report = self.report("gem", "Rejected: invalid gem request")
        self.assertEqual(report["pobState"], "request_invalid")
        self.assertFalse(report["localResultExists"])

    def test_invalid_reservation_request_is_bounded(self):
        report = self.report("reservation", "Rejected: invalid reservation request")
        self.assertEqual(report["pobState"], "request_invalid")
        self.assertFalse(report["localResultExists"])

    def test_invalid_budget_request_is_bounded(self):
        report = self.report("budget", "Rejected: invalid budget request")
        self.assertEqual(report["pobState"], "request_invalid")
        self.assertFalse(report["localResultExists"])

    def test_invalid_progression_request_is_bounded(self):
        report = self.report("progression", "Rejected: invalid progression request")
        self.assertEqual(report["pobState"], "request_invalid")
        self.assertFalse(report["localResultExists"])

    def test_stale_gem_status(self):
        report = self.report("gem", "Result exists: previous-request", stale=True)
        self.assertEqual(report["pobState"], "stale")
        self.assertEqual(report["analysisPollFreshness"], "delayed")

    def test_trade_classification_unchanged(self):
        report = self.report("trade", "Result exists: health-fixture")
        self.assertEqual(report["pobState"], "manual_trade")
        self.assertIsNone(report["analysisPollAgeSeconds"])
        self.assertEqual(report["analysisPollFreshness"], "unknown")


if __name__ == "__main__":
    unittest.main()
