"""Offline regression tests; no network or PoB process is launched."""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

from ai_polling import AdaptivePolling, local_result_path, wait_for_cycle


class FakeProcess:
    def __init__(self, on_wait=None, exit_at=None):
        self.now = 0
        self.waits = []
        self.on_wait = on_wait
        self.exit_at = exit_at

    def poll(self):
        return 0 if self.exit_at is not None and self.now >= self.exit_at else None

    def wait(self, timeout):
        self.waits.append(timeout)
        self.now += timeout
        if self.on_wait:
            self.on_wait(self)
        if self.poll() is not None:
            return 0
        raise subprocess.TimeoutExpired("fixture", timeout)


class AdaptivePollingTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        (self.root / "request.json").write_text(json.dumps({"id": "fixture"}), encoding="utf-8")
        self.result = self.root / "result-fixture.json"

    def test_bounded_warm_and_active_windows(self):
        p = AdaptivePolling(0)
        self.assertEqual(p.delay("idle", 0, 0), 5)
        self.assertEqual(p.delay("idle", 0, 60), 30)
        self.assertEqual(p.delay("staged", 0, 70), 5)
        self.assertEqual(p.delay("awaiting_pob", 0, 125), 5)
        self.assertEqual(p.delay("awaiting_pob", 0, 130), 30)
        self.assertEqual(p.delay("awaiting_pob", 0, 160), 30)
        self.assertEqual(p.delay("returned", 0, 165), 5)
        self.assertEqual(p.delay("returned", 0, 225), 30)

    def test_manual_approval_and_blocked_states_are_slow(self):
        for state in ("awaiting_manual_approval", "awaiting_manual_trade",
                      "opt_in_missing", "request_conflict", "unknown"):
            with self.subTest(state=state):
                self.assertEqual(AdaptivePolling(0).delay(state, 0, 0), 30)
        p = AdaptivePolling(0)
        p.delay("awaiting_manual_approval", 0, 0)
        self.assertEqual(p.delay("awaiting_pob", 0, 120), 5)

    def test_backoff_preserved(self):
        p = AdaptivePolling(0)
        self.assertEqual([p.delay("bridge_error", n, n) for n in range(1, 7)],
                         [30, 60, 120, 240, 300, 300])
        self.assertEqual(p.delay("idle", 0, 10), 30)

    def test_result_wakes_without_remote_polling(self):
        def publish(proc):
            if proc.now >= 2:
                self.result.write_text("{}", encoding="utf-8")
        for state in ("staged", "awaiting_pob", "awaiting_manual_approval",
                      "awaiting_manual_trade"):
            with self.subTest(state=state):
                if self.result.exists():
                    self.result.unlink()
                proc = FakeProcess(on_wait=publish)
                wait_for_cycle(proc, self.root, state, 0, 30, clock=lambda: proc.now)
                self.assertEqual(proc.waits, [1, 1])

    def test_no_wake_on_failure_or_completed_request(self):
        self.result.write_text("{}", encoding="utf-8")
        for state, failures, delay in (("awaiting_pob", 1, 30), ("returned", 0, 5),
                                        ("request_conflict", 0, 30)):
            with self.subTest(state=state):
                proc = FakeProcess()
                wait_for_cycle(proc, self.root, state, failures, delay, clock=lambda: proc.now)
                self.assertEqual(proc.waits, [delay])

    def test_wait_is_bounded_and_process_exit_stops(self):
        proc = FakeProcess()
        wait_for_cycle(proc, self.root, "awaiting_pob", 0, 5, clock=lambda: proc.now)
        self.assertEqual(proc.waits, [1] * 5)
        proc = FakeProcess(exit_at=2)
        wait_for_cycle(proc, self.root, "awaiting_pob", 0, 30, clock=lambda: proc.now)
        self.assertEqual(proc.waits, [1, 1])

    def test_invalid_local_identity_cannot_trigger_wake(self):
        for value in ("../outside", "a" * 65, None, 10):
            (self.root / "request.json").write_text(json.dumps({"id": value}), encoding="utf-8")
            self.assertIsNone(local_result_path(self.root))
        proc = FakeProcess()
        wait_for_cycle(proc, self.root, "staged", 0, 5, clock=lambda: proc.now)
        self.assertEqual(proc.waits, [5])


if __name__ == "__main__":
    unittest.main()
