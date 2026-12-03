"""Offline, request-scoped progression error diagnostics."""
import copy
import unittest

import ai_trade_mailbox as mailbox


def fixture(request_id="jug-progression-gem-20261203-01"):
    job = {"version": 1, "kind": "analysis",
           "id": request_id, "league": "Covens"}
    report = dict(job, generatedAt=1, status="error",
                  reason="offline calculation unavailable",
                  diagnostic={"stage": 23, "reason": 20, "errorLine": 3800,
                              "categories": 6, "category": 1})
    return job, report


class ProgressionMailboxTests(unittest.TestCase):
    def test_guard_error_diagnostic(self):
        job, report = fixture()
        self.assertEqual(mailbox.validate_report(report, job), report)

    def test_equipment_diagnostic_is_exactly_scoped(self):
        job, report = fixture("jug-progression-equipment-20261203-01")
        self.assertEqual(mailbox.validate_report(report, job), report)
        for invalid_id in ("jug-progression-equipment-20261203-02", "ordinary-analysis"):
            bad_job = dict(job, id=invalid_id)
            bad_report = dict(report, id=invalid_id)
            with self.subTest(request_id=invalid_id), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(bad_report, bad_job)
        for invalid in (dict(report["diagnostic"], stage=51),
                        dict(report["diagnostic"], reason="unexpected text")):
            with self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(dict(report, diagnostic=invalid), job)

    def test_budget_progression_diagnostic_is_exactly_scoped(self):
        job, report = fixture("jug-progression-budget-20261203-01")
        self.assertEqual(mailbox.validate_report(report, job), report)
        for invalid_id in ("jug-progression-budget-20261203-02", "ordinary-analysis"):
            bad_job = dict(job, id=invalid_id)
            bad_report = dict(report, id=invalid_id)
            with self.subTest(request_id=invalid_id), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(bad_report, bad_job)
        for invalid in (dict(report["diagnostic"], categories=8),
                        dict(report["diagnostic"], errorLine="private text")):
            with self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(dict(report, diagnostic=invalid), job)

    def test_combined_progression_diagnostic_is_exactly_scoped(self):
        job, report = fixture("jug-progression-combined-20261203-01")
        self.assertEqual(mailbox.validate_report(report, job), report)
        for invalid_id in ("jug-progression-combined-20261203-02", "ordinary-analysis"):
            bad_job = dict(job, id=invalid_id)
            bad_report = dict(report, id=invalid_id)
            with self.subTest(request_id=invalid_id), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(bad_report, bad_job)
        for invalid in (dict(report["diagnostic"], stage=51),
                        dict(report["diagnostic"], category="private text")):
            with self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(dict(report, diagnostic=invalid), job)

    def test_roadmap_progression_diagnostic_is_exactly_scoped(self):
        job, report = fixture("jug-progression-roadmap-20261203-01")
        self.assertEqual(mailbox.validate_report(report, job), report)
        for invalid_id in ("jug-progression-roadmap-20261203-02", "ordinary-analysis"):
            bad_job = dict(job, id=invalid_id)
            bad_report = dict(report, id=invalid_id)
            with self.subTest(request_id=invalid_id), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(bad_report, bad_job)
        for invalid in (dict(report["diagnostic"], reason=100),
                        dict(report["diagnostic"], category="private text")):
            with self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(dict(report, diagnostic=invalid), job)

    def test_previous_diagnostic_request_unchanged(self):
        for request_id in ("jug-progression-passive-20261203-03",
                           "jug-progression-passive-20261203-04"):
            job, report = fixture(request_id)
            with self.subTest(request_id=request_id):
                self.assertEqual(mailbox.validate_report(report, job), report)

    def test_old_error_unchanged(self):
        job, report = fixture()
        report.pop("diagnostic")
        job["id"] = report["id"] = "ordinary-analysis"
        self.assertEqual(mailbox.validate_report(report, job), report)

    def test_other_job_rejected(self):
        job, report = fixture()
        job["id"] = report["id"] = "ordinary-analysis"
        with self.assertRaises(mailbox.BridgeError):
            mailbox.validate_report(report, job)

    def test_success_cannot_carry_diagnostic(self):
        job, report = fixture()
        report["status"] = "ok"
        report.pop("reason")
        report["baseline"] = {"CharacterLevel": 78}
        with self.assertRaises(mailbox.BridgeError):
            mailbox.validate_report(report, job)

    def test_no_baseline_on_error(self):
        job, report = fixture()
        report["baseline"] = {"CharacterLevel": 78}
        with self.assertRaises(mailbox.BridgeError):
            mailbox.validate_report(report, job)

    def test_exact_numeric_bounds(self):
        job, report = fixture()
        for key, limit in {"stage": 50, "reason": 99, "errorLine": 100000,
                           "categories": 7, "category": 7}.items():
            for value in (True, None, "1", 1.0, -1, limit + 1, float("nan")):
                candidate = copy.deepcopy(report)
                candidate["diagnostic"][key] = value
                with self.subTest(key=key, value=value), self.assertRaises(mailbox.BridgeError):
                    mailbox.validate_report(candidate, job)

    def test_no_unexpected_or_missing_fields(self):
        job, report = fixture()
        for diagnostic in ({}, [], None, dict(report["diagnostic"], token="secret")):
            candidate = dict(report, diagnostic=diagnostic)
            with self.subTest(diagnostic=diagnostic), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(candidate, job)


if __name__ == "__main__":
    unittest.main()
