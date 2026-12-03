import copy
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import ai_trade_transport as transport
from ai_trade_mailbox import BridgeError, atomic_write
from ai_trade_approval import _snapshot

NOW = 1800000000


class TradeTransportTests(unittest.TestCase):
    def setUp(self):
        self.directory = TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.plan = {"version": 1, "kind": "trade_search", "id": "transport-fixture",
                     "realm": "pc", "league": "Covens", "slot": "Amulet",
                     "expectedLevel": 78, "maxLevel": 78, "maxChaos": 10,
                     "maxCandidates": 10, "currency": "chaos", "source": "manual",
                     "minResistance": {}}
        self.args = SimpleNamespace(league="Covens", level=100, max_chaos=10)
        (self.root / "auto-analysis.enabled").touch()
        atomic_write(self.root / "request.json", self.plan)

    def listing(self, amount=0.4):
        return {"source": "manual", "realm": "pc", "league": "Covens", "slot": "Amulet",
                "searchUrl": "https://www.pathofexile.com/trade/search/Covens/fixture",
                "listingId": None, "observedAt": NOW, "currency": "chaos", "amount": amount,
                "itemText": "Rarity: Rare\nFixture Amulet\nAmber Amulet\n--------\n+30 to maximum Life"}

    def collect(self, rows=None):
        _, digest = _snapshot(self.plan, "Covens", 100, 10, 78)
        phrase = "APPROVE " + self.plan["id"] + " " + digest
        if rows is None:
            rows = [self.listing()]
        with patch("time.time", return_value=NOW), patch("builtins.input", return_value=phrase), patch("builtins.print"):
            transport.collect(self.root, self.plan, "Covens", 100, 10, 78, lambda: rows)
        return transport.load_batch(self.root, self.plan)

    def report(self, batch):
        metrics = {key: 100 for key in transport.METRICS}
        row = {"id": batch["rows"][0]["id"], "available": 1, "gate": 1, "preservation": 7,
               "cost": 0.4, "remaining": 9.6, "rank": 1, "validation": 1, "scenarioEligible": 1,
               "marketConfirmed": 0, "recommendationEligible": 0,
               "score": 1.5, "perChaos": 3.75, "stats": dict(metrics, Life=107.5),
               "levelGate": 1, "compatibility": 1, "resources": 1, "coverage": 1}
        return {"version": 1, "kind": "trade_search", "id": self.plan["id"], "league": "Covens",
                "generatedAt": NOW, "status": "ok",
                "evaluation": {"reference": metrics, "referenceGate": 1, "preservation": 7,
                               "rows": [row], "bestPerformance": row["id"], "bestValue": row["id"]}}

    def test_remote_plan_alone_cannot_evaluate(self):
        with patch.object(transport, "read_remote", return_value=None), patch.object(transport, "api") as api:
            self.assertIn("awaiting local approval", transport.trade_cycle(self.root, self.args, "main", self.plan))
            api.assert_not_called()
        self.assertFalse(transport.batch_path(self.root, self.plan).exists())

    def test_filters_fail_closed(self):
        self.plan["minResistance"] = {"fire": 20}
        with self.assertRaises(BridgeError):
            transport.validate_plan(self.plan, "Covens", 100, 10)

    def test_collect_requires_explicit_consent_and_is_single_use(self):
        with patch("builtins.input", return_value="no"), patch("builtins.print"), self.assertRaises(BridgeError):
            transport.collect(self.root, self.plan, "Covens", 100, 10, 78, lambda: self.fail("read without approval"))
        batch = self.collect()
        self.assertEqual(batch["rows"][0]["priceUnits"], 400000)
        with self.assertRaises(BridgeError):
            self.collect()

    def test_tampered_evidence_and_missing_receipt(self):
        batch = self.collect()
        path = transport.batch_path(self.root, self.plan)
        changed = copy.deepcopy(batch)
        changed["rows"][0]["itemText"] += "\n+100 to maximum Life"
        atomic_write(path, changed)
        with self.assertRaises(BridgeError):
            transport.load_batch(self.root, self.plan)
        atomic_write(path, batch)
        (self.root / "trade-approvals" / (self.plan["id"] + ".used.json")).unlink()
        with self.assertRaises((BridgeError, OSError)):
            transport.load_batch(self.root, self.plan)

    def test_valid_result_and_rank_tampering(self):
        batch = self.collect()
        report = self.report(batch)
        self.assertEqual(transport.validate_result(report, self.plan, batch), report)
        for key, value in (("marketConfirmed", 1), ("recommendationEligible", 1), ("rank", 2),
                           ("remaining", 9.5), ("perChaos", 99), ("coverage", 0),
                           ("itemText", "not allowed"), ("id", "wrong")):
            with self.subTest(key=key):
                changed = copy.deepcopy(report)
                changed["evaluation"]["rows"][0][key] = value
                with self.assertRaises(BridgeError):
                    transport.validate_result(changed, self.plan, batch)
        changed = copy.deepcopy(report)
        changed["evaluation"]["bestValue"] = "current"
        with self.assertRaises(BridgeError):
            transport.validate_result(changed, self.plan, batch)

    def test_expired_ok_and_bounded_error(self):
        batch = self.collect()
        report = self.report(batch)
        report["generatedAt"] = NOW + 300
        with self.assertRaises(BridgeError):
            transport.validate_result(report, self.plan, batch)
        report.pop("evaluation")
        report.update(status="error", reason="offline calculation unavailable")
        self.assertEqual(transport.validate_result(report, self.plan, batch), report)

    def test_empty_batch_fallback(self):
        batch = self.collect([])
        report = {"version": 1, "kind": "trade_search", "id": self.plan["id"], "league": "Covens",
                  "generatedAt": NOW, "status": "ok", "evaluation": {
                      "reference": {key: 100 for key in transport.METRICS}, "referenceGate": 1,
                      "preservation": 7, "rows": [], "bestPerformance": "current", "bestValue": "current"}}
        self.assertEqual(transport.validate_result(report, self.plan, batch), report)

    def test_conflict_does_not_replace_unfinished_request(self):
        other = dict(self.plan, id="other")
        atomic_write(self.root / "request.json", other)
        with patch.object(transport, "read_remote", return_value=None):
            self.assertIn("outstanding", transport.trade_cycle(self.root, self.args, "main", self.plan))
        self.assertEqual(json.loads((self.root / "request.json").read_text()), other)

    def test_publish_only_safe_report_after_privacy_check(self):
        batch = self.collect()
        report = self.report(batch)
        atomic_write(self.root / ("result-" + self.plan["id"] + ".json"), report)
        with patch.object(transport, "read_remote", return_value=None), patch.object(transport, "verify_private", return_value="other"), patch.object(transport, "api") as api:
            with self.assertRaises(BridgeError):
                transport.trade_cycle(self.root, self.args, "main", self.plan)
            api.assert_not_called()
        with patch.object(transport, "read_remote", return_value=None), patch.object(transport, "verify_private", return_value="main"), patch.object(transport, "api") as api:
            self.assertIn("Returned result", transport.trade_cycle(self.root, self.args, "main", self.plan))
            import base64
            payload = api.call_args.args[2]
            sent = json.loads(base64.b64decode(payload["content"]))
            self.assertEqual(sent, report)
            self.assertNotIn("itemText", json.dumps(sent))
            self.assertNotIn("searchUrl", json.dumps(sent))

    def test_cancel_before_batch_and_refuse_reuse(self):
        with patch("time.time", return_value=NOW):
            transport.cancel(self.root, self.plan, "Covens", 100, 10)
            with patch.object(transport, "read_remote", return_value=None), patch.object(transport, "verify_private", return_value="main"), patch.object(transport, "api") as api:
                self.assertIn("Returned result", transport.trade_cycle(self.root, self.args, "main", self.plan))
                api.assert_called_once()
            with self.assertRaises(BridgeError):
                self.collect()
            with self.assertRaises(BridgeError):
                transport.cancel(self.root, self.plan, "Covens", 100, 10)


if __name__ == "__main__":
    unittest.main()
