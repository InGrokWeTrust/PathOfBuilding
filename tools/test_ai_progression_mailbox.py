"""Offline, request-scoped progression error diagnostics."""
import copy
import unittest
import tempfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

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


def roadmap_job():
    return {"version": 1, "kind": "progression", "id": "progression-test", "league": "Covens",
            "expectedLevel": 78, "expectedPointsUsed": 98, "targetLevel": 80, "maxChaos": 1,
            "actions": [
                {"id": "ring", "kind": "item", "earliest": 79, "slot": "Ring 1",
                 "requiredLevel": 46, "currency": "chaos", "amount": 0.4, "itemText": "synthetic ring"},
                {"id": "amulet", "kind": "item", "earliest": 79, "slot": "Amulet",
                 "requiredLevel": 60, "currency": "chaos", "amount": 0.6, "itemText": "synthetic amulet"},
                {"id": "gem", "kind": "natural_gem", "earliest": 79, "groupIndex": 2, "gemIndex": 1,
                 "expectedGemId": "Metadata/Items/Gems/SkillGemSunder", "level": 19, "quality": 0}],
            "routes": [
                {"id": "early", "checkpoints": [{"level": 79, "actions": ["ring"]},
                                                {"level": 80, "actions": ["amulet", "gem"]}]},
                {"id": "wrong", "checkpoints": [{"level": 79, "actions": []},
                                                 {"level": 80, "actions": ["amulet", "ring", "gem"]}]},
                {"id": "natural", "checkpoints": [{"level": 79, "actions": ["gem"]},
                                                   {"level": 80, "actions": []}]}]}


def roadmap_report(job, missing=None):
    plan, catalog = mailbox.progression_plan(job, "Covens", 100, 100)
    rows = []
    for level, key in plan:
        s = dict(level=level, key=key, gate=1, preservation=7, available=1)
        if missing == (level, key):
            s.update(gate=-1, available=0)
        else:
            ratio = 1 if key == "reference" else 1 + 0.1 * len(key.split("+"))
            s.update(CombinedDPS=1000*ratio, TotalEHP=1000, Life=1000, Mana=100,
                     LifeReserved=0, ManaReserved=50, LifeUnreserved=1000, ManaUnreserved=50,
                     score=((ratio+1+0.5)/2.5-1)*100, compat=1, resources=1, structure=1,
                     coverage=1, levelGate=1, pointsMet=1, gemMet=1, referenceGate=1,
                     skillCount=11, calculatedCount=11)
            if key == "amulet":
                s.update(compat=0, gate=0)
        rows.append(s)
    ranked = mailbox.progression_expected(job, {(s["level"], s["key"]): s for s in rows}, catalog)
    result = {k: job[k] for k in ("version", "kind", "id", "league", "expectedLevel",
                                 "expectedPointsUsed", "targetLevel", "maxChaos")}
    result.update(generatedAt=1, status="ok", preservation=7, states=rows, roadmaps=ranked)
    return result


class ProgressionIntegrationTests(unittest.TestCase):
    def test_request_and_exact_state_plan(self):
        job = roadmap_job()
        self.assertEqual(mailbox.validate_request(job, "Covens", 80, 1), job)
        plan, _ = mailbox.progression_plan(job, "Covens", 80, 1)
        self.assertEqual(plan, [(79, "reference"), (79, "gem"), (79, "ring"), (80, "reference"),
                                (80, "amulet"), (80, "amulet+gem+ring"), (80, "amulet+ring"),
                                (80, "gem"), (80, "ring")])

    def test_local_approval(self):
        job = roadmap_job()
        for league, level, cap in (("other", 80, 1), ("Covens", 79, 1), ("Covens", 80, 0)):
            with self.subTest(league=league, level=level, cap=cap), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_request(job, league, level, cap)

    def test_reject_bad_context_and_fields(self):
        job = roadmap_job()
        for changes in ({"expectedLevel": True}, {"expectedPointsUsed": -1}, {"targetLevel": 85},
                        {"maxChaos": 1.0}, {"unknown": 1}, {"actions": {}}, {"routes": []}):
            with self.subTest(changes=changes), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_request(dict(job, **changes), "Covens", 100, 100)

    def test_reject_bad_actions(self):
        for index, changes in ((0, {"amount": 0}), (0, {"amount": 0.0000001}),
                               (0, {"amount": True}), (0, {"itemText": "\x00"}),
                               (0, {"requiredLevel": 101}), (1, {"slot": "Ring 1"}),
                               (1, {"id": "ring"}), (2, {"quality": 21}),
                               (2, {"expectedGemId": "bad\nid"}), (2, {"gemIndex": 0})):
            job = roadmap_job()
            job["actions"][index].update(changes)
            with self.subTest(changes=changes), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_request(job, "Covens", 100, 100)

    def test_reject_bad_route(self):
        for actions in (["ring", "ring"], ["unknown"], {"1": "ring"}, [True]):
            job = roadmap_job()
            job["routes"][0]["checkpoints"][0]["actions"] = actions
            with self.subTest(actions=actions), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_request(job, "Covens", 100, 100)
        job = roadmap_job()
        job["routes"][0]["checkpoints"][1]["level"] = 79
        with self.assertRaises(mailbox.BridgeError):
            mailbox.validate_request(job, "Covens", 100, 100)

    def test_report_replays_dependency_and_budget(self):
        job = roadmap_job()
        report = roadmap_report(job)
        self.assertEqual(mailbox.validate_report(report, job), report)
        rows = {r["id"]: r for r in report["roadmaps"]["rows"]}
        self.assertEqual(report["roadmaps"]["best"], "early")
        self.assertEqual(rows["early"]["totalCost"], 1)
        self.assertEqual(rows["early"]["remaining"], 0)
        self.assertEqual(rows["wrong"]["gate"], 0)
        self.assertEqual(rows["wrong"]["finalScore"], rows["early"]["finalScore"])
        self.assertEqual(rows["natural"]["totalCost"], 0)

    def test_missing_native_evidence_is_not_promoted(self):
        job = roadmap_job()
        report = roadmap_report(job, missing=(80, "ring"))
        self.assertEqual(mailbox.validate_report(report, job), report)
        rows = {r["id"]: r for r in report["roadmaps"]["rows"]}
        self.assertEqual(rows["early"]["gate"], -1)
        self.assertEqual(report["roadmaps"]["best"], "natural")

    def test_unknown_and_over_budget(self):
        for amount, currency, gate in ((0.600001, "chaos", 0), (None, "unknown", -1)):
            job = roadmap_job()
            a = job["actions"][1]
            a["currency"] = currency
            if amount is None:
                a.pop("amount")
            else:
                a["amount"] = amount
            report = roadmap_report(job)
            self.assertEqual(mailbox.validate_report(report, job), report)
            rows = {r["id"]: r for r in report["roadmaps"]["rows"]}
            self.assertEqual(rows["early"]["gate"], gate)

    def test_reject_tampered_result(self):
        job = roadmap_job()
        report = roadmap_report(job)
        for key, value in (("score", 999), ("gate", 0), ("preservation", 6),
                           ("key", "wrong"), ("calculatedCount", 10), ("itemText", "secret"),
                           ("referenceGate", 0)):
            bad = copy.deepcopy(report)
            bad["states"][1][key] = value
            with self.subTest(key=key), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(bad, job)
        for key, value in (("totalCost", 0.5), ("rank", 2), ("marketConfirmed", 1),
                           ("recommendationEligible", 1), ("gate", 0), ("frontier", 0)):
            bad = copy.deepcopy(report)
            bad["roadmaps"]["rows"][0][key] = value
            with self.subTest(key=key), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(bad, job)
        bad = copy.deepcopy(report)
        bad["states"].pop()
        with self.assertRaises(mailbox.BridgeError):
            mailbox.validate_report(bad, job)

    def test_state_limit(self):
        job = roadmap_job()
        job["targetLevel"] = 84
        job["actions"] = [{"id": "p" + str(i), "kind": "passive", "nodeId": i, "earliest": 79}
                          for i in range(1, 7)]
        job["routes"] = [{"id": "r" + str(i), "checkpoints": [
            {"level": n, "actions": ["p" + str(i)] if n == 79 else []}
            for n in range(79, 85)]} for i in range(1, 7)]
        with self.assertRaises(mailbox.BridgeError):
            mailbox.validate_request(job, "Covens", 100, 100)

    def test_offline_opt_in_and_staging(self):
        job = roadmap_job()
        args = SimpleNamespace(league="Covens", level=100, max_chaos=1)
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            with patch.object(mailbox, "verify_private", return_value="main"), \
                    patch.object(mailbox, "read_remote", side_effect=lambda path, branch, limit: job if path == "request.json" else None):
                self.assertIn("Offline analysis paused", mailbox.cycle(root, args))
                self.assertFalse((root / "request.json").exists())
                (root / "auto-analysis.enabled").touch()
                self.assertIn("New offline analysis staged", mailbox.cycle(root, args))
                self.assertEqual(mailbox.read_local(root / "request.json", mailbox.MAX_REQUEST), job)
                self.assertIn("Offline analysis ready", mailbox.cycle(root, args))

    def test_error_has_no_character_data(self):
        job = roadmap_job()
        report = {k: job[k] for k in ("version", "kind", "id", "league")}
        report.update(generatedAt=1, status="error", reason="offline calculation unavailable")
        self.assertEqual(mailbox.validate_report(report, job), report)
        for fields in ({"states": []}, {"reason": "private path"}, {"diagnostic": {}}, {"preservation": 7}):
            with self.subTest(fields=fields), self.assertRaises(mailbox.BridgeError):
                mailbox.validate_report(dict(report, **fields), job)


if __name__ == "__main__":
    unittest.main()
