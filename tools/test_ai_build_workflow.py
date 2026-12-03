"""Offline workflow sequencing checks using existing schema fixtures."""
import copy
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from ai_build_workflow import (ACTIVE_FILE, CHILD_FILE, StopWorkflow, WaitForChild,
                               assessment_job, child_id, execute, protect_active,
                               run_child, validate_workflow, workflow_cycle)
from ai_trade_mailbox import BridgeError, atomic_write, read_local, MAX_REQUEST
import test_ai_budget_coordination as coordination_fixtures


class BuildWorkflowTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        fixture = coordination_fixtures.BudgetCoordinationTests()
        fixture.setUp()
        self.base = fixture.assessment
        self.gem = fixture.gem
        self.reservation = fixture.reservation
        self.parent = dict(version=1, kind="workflow", id="workflow-test",
                           league="Covens", expectedLevel=78, maxChaos=3,
                           inputs={"gems": {"candidates": self.gem["request"]["candidates"]},
                                   "resources": {"candidates": self.reservation["request"]["candidates"]}},
                           prices={"gems": {"quality": 0.5}, "resources": {"aura": 0}})
        self.args = SimpleNamespace(league="Covens", level=78, max_chaos=3)

    def current(self):
        return read_local(self.root / "request.json", MAX_REQUEST)

    def result(self, job, fixture):
        report = copy.deepcopy(fixture)
        report.update(id=job["id"], kind=job["kind"], generatedAt=10)
        atomic_write(self.root / ("result-" + job["id"] + ".json"), report)

    def next_step(self, expected_kind, expected_id):
        with self.assertRaises(WaitForChild):
            execute(self.root, self.parent, 10, 11, 78)
        job = self.current()
        self.assertEqual(job["kind"], expected_kind)
        self.assertEqual(job["id"], expected_id)
        marker = read_local(self.root / CHILD_FILE, MAX_REQUEST)
        self.assertEqual(marker["childId"], job["id"])
        self.assertEqual(marker["parentId"], self.parent["id"])
        return job

    def test_serial_execution_and_verified_budget(self):
        first = self.next_step("assessment", child_id(self.parent, "initial"))
        self.assertEqual(read_local(self.root / CHILD_FILE, MAX_REQUEST)["initial"], 1)
        self.result(first, self.base)
        # Assessment has no hard failures and no advisory issues. Equipment
        # lacks input, passives lack input, gems precede optional resources.
        gem = self.next_step("gem", child_id(self.parent, "gems"))
        self.result(gem, self.gem["report"])
        check = self.next_step("assessment", child_id(self.parent, "verify-gems"))
        self.result(check, self.base)
        res = self.next_step("reservation", child_id(self.parent, "resources"))
        self.result(res, self.reservation["report"])
        check = self.next_step("assessment", child_id(self.parent, "verify-resources"))
        self.result(check, self.base)
        done = execute(self.root, self.parent, 10, 11, 78)
        self.assertEqual(done["evaluatedCount"], 2)
        self.assertEqual(done["inputRequiredCount"], 2)
        self.assertEqual(done["budget"]["bestPaidValue"]["id"], "quality")
        self.assertEqual(done["budget"]["bestZeroCostEstimate"]["id"], "aura")
        self.assertEqual(done["allocatedChaos"], 0)
        self.assertEqual(done["recommendationEligible"], 0)
        self.assertEqual(done, execute(self.root, self.parent, 10, 11, 78))

    def test_reference_change_stops(self):
        self.result(self.next_step("assessment", child_id(self.parent, "initial")), self.base)
        self.result(self.next_step("gem", child_id(self.parent, "gems")), self.gem["report"])
        check = self.next_step("assessment", child_id(self.parent, "verify-gems"))
        changed = copy.deepcopy(self.base)
        changed["baseline"]["Life"] += 1
        self.result(check, changed)
        with self.assertRaisesRegex(StopWorkflow, "reference_changed"):
            execute(self.root, self.parent, 10, 11, 78)

    def test_manual_child_requires_existing_approval_intake(self):
        self.parent["inputs"] = {"equipment": {"slot": "Amulet", "maxChaos": 3, "maxCandidates": 2}}
        self.parent["prices"] = {}
        self.result(self.next_step("assessment", child_id(self.parent, "initial")), self.base)
        child = self.next_step("trade_search", child_id(self.parent, "equipment"))
        self.assertEqual(child["source"], "manual")
        with self.assertRaisesRegex(WaitForChild, "awaiting local approval"):
            execute(self.root, self.parent, 10, 11, 78)
        self.assertEqual(self.current(), child)

    def test_pending_child_not_overwritten(self):
        other = dict(id="other")
        atomic_write(self.root / "request.json", other)
        with self.assertRaisesRegex(WaitForChild, "outstanding"):
            run_child(self.root, self.parent, assessment_job(self.parent, "initial"), 10, 11)
        self.assertEqual(self.current(), other)

    def test_expiry_prevents_new_dispatch(self):
        with self.assertRaisesRegex(StopWorkflow, "workflow_expired"):
            run_child(self.root, self.parent, assessment_job(self.parent, "initial"), 10, 910)
        self.assertFalse((self.root / "request.json").exists())

    def test_scope_and_price_validation(self):
        self.assertEqual(validate_workflow(self.parent, "Covens", 78, 3), self.parent)
        for field, value in (("maxChaos", 4), ("expectedLevel", 79),
                             ("id", "wf-forbidden"), ("prices", {"gems": {"bad": 1}}),
                             ("inputs", {"legacy": {}})):
            with self.subTest(field=field), self.assertRaises(BridgeError):
                validate_workflow(dict(self.parent, **{field: value}), "Covens", 78, 3)

    def test_opt_in_and_remote_parent_protection(self):
        with patch("ai_build_workflow.read_remote", return_value=None):
            self.assertIn("paused", workflow_cycle(self.root, self.args, "main", self.parent))
            self.assertFalse((self.root / ACTIVE_FILE).exists())
            (self.root / "auto-analysis.enabled").touch()
            self.assertIn("staged", workflow_cycle(self.root, self.args, "main", self.parent))
            with self.assertRaises(BridgeError):
                protect_active(self.root, {"id": "other"}, "main")
            protect_active(self.root, self.parent, "main")

    def test_bounded_child_failure_diagnostic(self):
        (self.root / "auto-analysis.enabled").touch()
        with patch("ai_build_workflow.time.time", return_value=10), \
             patch("ai_build_workflow.read_remote", side_effect=lambda path, *_: self.parent if path == "request.json" else None), \
             patch("ai_build_workflow.verify_private", return_value="main"), \
             patch("ai_build_workflow.api") as publish:
            self.assertIn("staged", workflow_cycle(self.root, self.args, "main", self.parent))
            child = self.current()
            d = dict(phase=1, code=3, categories=0, category=0, errorLine=0)
            error = dict(version=1, league="Covens", status="error",
                         reason="offline calculation unavailable", workflowDiagnostic=d)
            self.result(child, error)
            self.assertIn("Returned result", workflow_cycle(self.root, self.args, "main", self.parent))
            parent = read_local(self.root / "result-workflow-test.json", 1024 * 1024)
            self.assertEqual(parent["reason"], "child_failed")
            self.assertEqual(parent["diagnostic"], dict(d, childId=child["id"], childKind="assessment"))
            publish.assert_called_once()
            self.assertEqual(self.current(), child)

    def test_diagnostic_rejects_unbounded_or_success_fields(self):
        child = assessment_job(self.parent, "initial")
        base = dict(version=1, league="Covens", status="error",
                    reason="offline calculation unavailable")
        for d in (dict(phase=1, code=99, categories=0, category=0, errorLine=0),
                  dict(phase=2, code=21, categories=7, category=0, errorLine=1000001),
                  dict(phase=2, code=21, categories=7, category=0, errorLine=0, text="private"),
                  dict(phase=True, code=1, categories=0, category=0, errorLine=0)):
            self.result(child, dict(base, workflowDiagnostic=d))
            with self.subTest(d=d), self.assertRaises(BridgeError):
                run_child(self.root, self.parent, child, 10, 11)
        self.result(child, dict(self.base, workflowDiagnostic=dict(
            phase=2, code=21, categories=7, category=0, errorLine=0)))
        with self.assertRaises(BridgeError):
            run_child(self.root, self.parent, child, 10, 11)

    def test_empty_workflow_publishes_only_parent(self):
        self.parent["inputs"], self.parent["prices"] = {}, {}
        (self.root / "auto-analysis.enabled").touch()
        with patch("ai_build_workflow.time.time", return_value=10), \
             patch("ai_build_workflow.read_remote", side_effect=lambda path, *_: self.parent if path == "request.json" else None), \
             patch("ai_build_workflow.verify_private", return_value="main"), \
             patch("ai_build_workflow.api") as publish:
            self.assertIn("staged", workflow_cycle(self.root, self.args, "main", self.parent))
            self.result(self.current(), self.base)
            self.assertIn("Returned result", workflow_cycle(self.root, self.args, "main", self.parent))
            publish.assert_called_once()
            self.assertIn("result-workflow-test.json", publish.call_args.args[0])
            self.assertFalse((self.root / ACTIVE_FILE).exists())
            self.assertFalse((self.root / CHILD_FILE).exists())


if __name__ == "__main__":
    unittest.main()
