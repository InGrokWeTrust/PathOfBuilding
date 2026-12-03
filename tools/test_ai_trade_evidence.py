"""Focused offline tests: all rows are deliberately fabricated fixtures."""
import hashlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from ai_trade_approval import approve_manual_plan
from ai_trade_evidence import validate_manual_listing_batch
from ai_trade_intake import manual_intake
from ai_trade_mailbox import BridgeError


class TradeEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.plan = {
            "version": 1, "kind": "trade_search", "id": "evidence-test-01",
            "realm": "pc", "league": "Covens", "slot": "Ring 1",
            "expectedLevel": 78, "maxLevel": 78, "maxChaos": 10,
            "maxCandidates": 2, "currency": "chaos", "source": "manual",
            "minResistance": {},
        }
        self.raw = ("Item Class: Rings\nRarity: Rare\nFixture Ring\nAmethyst Ring\n"
                    "--------\n+20 to maximum Life\n--------\nNote: ~b/o 0.4 chaos")

    def row(self, **changes):
        row = {
            "source": "manual", "realm": "pc", "league": "Covens",
            "slot": "Ring 1", "searchUrl": "https://www.pathofexile.com/trade/search/Covens/fixtureQuery",
            "listingId": None, "observedAt": 1001, "currency": "chaos",
            "amount": 0.4, "itemText": self.raw,
        }
        row.update(changes)
        return row

    def validate(self, rows, issued_at=1000, now=1010):
        return validate_manual_listing_batch(self.plan, rows, issued_at=issued_at, now=now)

    def test_manual_observation_not_market_confirmation(self):
        original = self.row()
        row = self.validate([original])[0]
        self.assertEqual(row["amount"], 0.4)
        self.assertEqual(row["priceUnits"], 400000)
        self.assertEqual(row["manualObserved"], 1)
        self.assertEqual(row["marketConfirmed"], 0)
        self.assertEqual(row["recommendationEligible"], 0)
        self.assertIsNone(row["listingId"])
        self.assertNotIn("Note:", row["itemText"])
        self.assertEqual(row["id"], hashlib.sha256(row["itemText"].encode()).hexdigest())
        self.assertIn("Note:", original["itemText"])
        self.assertEqual(self.validate([]), [])

    def test_exact_scope_fields_and_source(self):
        for change in ({"source": "hypothetical"}, {"source": "api"}, {"realm": "xbox"},
                       {"slot": "Ring 2"}, {"league": "Standard"}, {"marketConfirmed": 1},
                       {"seller": "not allowed"}, {"recommendationEligible": 1}):
            with self.subTest(change=change), self.assertRaises(BridgeError):
                self.validate([self.row(**change)])
        for key in self.row():
            row = self.row()
            del row[key]
            with self.subTest(missing=key), self.assertRaises(BridgeError):
                self.validate([row])

    def test_official_query_reference_and_optional_listing_id(self):
        for value in ("https://www.pathofexile.com.evil.invalid/trade/search/Covens/x",
                      "https://www.pathofexile.com/trade/search/Standard/x",
                      "https://www.pathofexile.com/trade/search/Covens/x?extra=1",
                      "http://www.pathofexile.com/trade/search/Covens/x",
                      "https://www.pathofexile.com/trade/search/Covens/../x"):
            with self.subTest(value=value), self.assertRaises(BridgeError):
                self.validate([self.row(searchUrl=value)])
        for value in ("", "../id", "x" * 129, 123):
            with self.subTest(value=value), self.assertRaises(BridgeError):
                self.validate([self.row(listingId=value)])
        self.assertEqual(self.validate([self.row(listingId="reported-1")])[0]["listingId"], "reported-1")

    def test_exact_price_and_budget(self):
        raw = self.raw.split("\nNote:")[0]
        for value in (0, -1, 10.000001, 0.0000001, True, "0.4", float("nan"), float("inf")):
            with self.subTest(value=value), self.assertRaises(BridgeError):
                self.validate([self.row(amount=value, itemText=raw)])
        for value, units in ((0.000001, 1), (10, 10000000), (0.123456, 123456)):
            with self.subTest(value=value):
                self.assertEqual(self.validate([self.row(amount=value, itemText=raw)])[0]["priceUnits"], units)
        with self.assertRaises(BridgeError):
            self.validate([self.row(currency="divine")])

    def test_conflicting_or_unsupported_price_note(self):
        for text in (self.raw.replace("0.4 chaos", "0.5 chaos"),
                     self.raw.replace("chaos", "divine"),
                     self.raw + "\nNote: ~b/o 0.4 chaos"):
            with self.subTest(text=text), self.assertRaises(BridgeError):
                self.validate([self.row(itemText=text)])
        self.assertEqual(self.validate([self.row(itemText=self.raw.replace("~b/o", "~price"))])[0]["amount"], 0.4)

    def test_freshness_and_approval_window(self):
        for value in (999, 1011, True, 1001.0):
            with self.subTest(value=value), self.assertRaises(BridgeError):
                self.validate([self.row(observedAt=value)])
        for now in (999, 1300, 1301):
            with self.subTest(now=now), self.assertRaises(BridgeError):
                self.validate([], now=now)
        self.assertEqual(self.validate([self.row(observedAt=1000)], now=1299)[0]["observedAt"], 1000)

    def test_duplicate_identity_and_item_fingerprint(self):
        distinct = self.raw.replace("Fixture Ring", "Another Fixture")
        with self.assertRaises(BridgeError):
            self.validate([self.row(listingId="same"), self.row(listingId="same", itemText=distinct)])
        modified = self.raw.replace("0.4 chaos", "0.5 chaos").replace("\n", "\r\n")
        with self.assertRaises(BridgeError):
            self.validate([self.row(), self.row(itemText=modified, amount=0.5)])
        self.assertEqual(len(self.validate([self.row(), self.row(itemText=distinct)])), 2)

    def test_bounded_supported_item_evidence(self):
        for raw in ("", "not an item", self.raw + "\nCorrupted", self.raw + "\nMirrored",
                    self.raw + "\nUnidentified", self.raw + "\x00", self.raw + "x" * 4096):
            with self.subTest(raw=raw[:80]), self.assertRaises(BridgeError):
                self.validate([self.row(itemText=raw)])
        with self.assertRaises(BridgeError):
            self.validate([self.row()] * 3)

    def test_approved_session_validates_before_completion(self):
        with tempfile.TemporaryDirectory() as folder, patch("ai_trade_approval.time.time", return_value=1010):
            root = Path(folder)
            args = ("Covens", 100, 10, 78)
            for valid in (False, True):
                plan = {**self.plan, "id": "evidence-session-" + str(valid)}
                digest = hashlib.sha256(json.dumps(plan, sort_keys=True, separators=(",", ":"),
                                                   allow_nan=False).encode()).hexdigest()
                with patch("builtins.input", return_value="APPROVE " + plan["id"] + " " + digest), \
                        patch("sys.stdout", new_callable=io.StringIO):
                    approve_manual_plan(root, plan, *args)
                with manual_intake(root, plan, *args) as session:
                    if not valid:
                        with self.assertRaises(BridgeError):
                            session.submit_listings([self.row(observedAt=1010, amount=0.5)])
                        self.assertEqual(session.state, "failed")
                    else:
                        evidence = session.submit_listings([self.row(observedAt=1010)])
                        self.assertEqual(evidence[0]["marketConfirmed"], 0)
                        self.assertEqual(session.state, "completed")
                    with self.assertRaises(BridgeError):
                        session.submit_listings([])


if __name__ == "__main__":
    unittest.main()
