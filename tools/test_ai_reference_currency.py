"""Offline currency-source contract tests. No real transport is invoked."""
import copy
import unittest
from unittest.mock import Mock, patch

from ai_reference_currency import (CurrencyCollector, SourceError, IDS, HOST,
                                   _unique_keys, _bad_constant, _NoRedirect)


class CurrencyTests(unittest.TestCase):
    def setUp(self):
        self.now = 72123
        self.scope = {"sourceCommit": "a" * 40, "inputSHA256": "b" * 64,
                      "referenceInputSHA256": "c" * 64, "league": "Fixture",
                      "realm": "pc", "patch": "3.30.0", "treeVersion": "3_29"}
        self.agent = "OAuth fixture/1.0 (contact: fixture@example.invalid)"
        self.hour = 68400
        self.response = {"next_change_id": self.hour + 3600,
                         "markets": [self.market("divine", 3, 600),
                                     self.market("mirror", 2, 30000, reverse=True),
                                     self.market("divine", 1, 999, league="Other")]}
        self.fetch = Mock(side_effect=lambda *_: copy.deepcopy(self.response))
        self.collector = CurrencyCollector("a" * 40, self.agent, fetch=self.fetch,
                                           clock=lambda: self.now)

    def market(self, currency, amount, chaos, reverse=False, league="Fixture"):
        pair = [IDS[currency], IDS["chaos"]]
        if reverse:
            pair.reverse()
        return {"league": league, "market_pair": pair, "market_id": "|".join(pair),
                "volume_traded": {IDS[currency]: amount, IDS["chaos"]: chaos}}

    def grant(self, scope=None):
        return self.collector.approve(self.scope if scope is None else scope, lambda _: True)

    def collect(self):
        return self.collector.collect(self.grant(), self.scope)

    def test_explicit_one_use_and_private_url(self):
        seen = []
        token = self.collector.approve(self.scope, lambda v: seen.append(v) is None)
        self.fetch.assert_not_called()
        result = self.collector.collect(token, self.scope)
        self.fetch.assert_called_once_with(HOST + "/68400", self.agent)
        self.assertTrue(seen[0]["noItemsOrAccountData"])
        self.assertEqual(result["scope"], self.scope)
        self.assertEqual(result["status"], "observed")
        self.assertEqual([x["quoteVolume"]/x["baseVolume"] for x in result["rates"]], [200, 15000])
        self.assertEqual([x["observedAt"] for x in result["rates"]], [72000, 72000])
        self.assertNotIn("marketConfirmed", result)
        with self.assertRaisesRegex(SourceError, "approval_required"):
            self.collector.collect(token, self.scope)

    def test_denied_and_forged(self):
        for decision in (False, None, 1, "yes"):
            with self.assertRaisesRegex(SourceError, "approval_declined"):
                self.collector.approve(self.scope, lambda _: decision)
        with self.assertRaisesRegex(SourceError, "approval_required"):
            self.collector.collect({"approved": True}, self.scope)
        self.fetch.assert_not_called()

    def test_invalid_scope_and_identity(self):
        for key, value in (("league", ""), ("realm", "poe2"), ("patch", "3.30"),
                           ("sourceCommit", "e"*40), ("inputSHA256", "not-a-hash"),
                           ("treeVersion", "bad")):
            scoped = {**self.scope, key: value}
            with self.assertRaisesRegex(SourceError, "scope_invalid"):
                self.grant(scoped)
        for agent in ("", "Path of Building/1", self.agent + "\nInjected"):
            with self.assertRaisesRegex(SourceError, "provider_unconfigured"):
                CurrencyCollector("a"*40, agent, fetch=self.fetch)
        self.fetch.assert_not_called()

    def test_changed_scope_consumes_grant(self):
        token = self.grant()
        with self.assertRaisesRegex(SourceError, "scope_changed"):
            self.collector.collect(token, {**self.scope, "league": "Other"})
        with self.assertRaisesRegex(SourceError, "approval_required"):
            self.collector.collect(token, self.scope)
        self.fetch.assert_not_called()

    def test_expiration_and_boundary(self):
        token = self.grant()
        self.now += 120
        with self.assertRaisesRegex(SourceError, "approval_expired"):
            self.collector.collect(token, self.scope)
        self.now = 75599
        token = self.grant()
        self.now += 1
        with self.assertRaisesRegex(SourceError, "approval_expired"):
            self.collector.collect(token, self.scope)
        self.fetch.assert_not_called()

    def test_scope_changed_while_confirming(self):
        def mutate(_):
            self.scope["league"] = "Other"
            return True
        with self.assertRaisesRegex(SourceError, "scope_changed"):
            self.collector.approve(self.scope, mutate)
        self.fetch.assert_not_called()

    def test_cache_and_hour_limit(self):
        self.assertEqual(self.collect()["status"], "observed")
        self.assertEqual(self.collect()["status"], "observed")
        self.assertEqual(self.fetch.call_count, 1)
        other = {**self.scope, "league": "Other"}
        result = self.collector.collect(self.grant(other), other)
        self.assertEqual(len(result["rates"]), 1)
        self.assertEqual(result["rates"][0]["quoteVolume"], 999)
        realm = {**self.scope, "realm": "xbox"}
        result = self.collector.collect(self.grant(realm), realm)
        self.assertEqual(result["status"], "hour_limit")
        self.assertEqual(self.fetch.call_count, 1)
        self.now += 3600
        self.response["next_change_id"] += 3600
        result = self.collector.collect(self.grant(realm), realm)
        self.assertEqual(result["status"], "observed")
        self.fetch.assert_called_with(HOST + "/xbox/72000", self.agent)

    def test_rate_limit_fail_closed(self):
        self.fetch.side_effect = SourceError("rate_limited")
        self.assertEqual(self.collect()["status"], "rate_limited")
        self.now += 3600
        with self.assertRaisesRegex(SourceError, "source_blocked"):
            self.grant()
        self.fetch.assert_called_once()

    def test_unavailable_no_retry(self):
        self.fetch.side_effect = OSError("private details")
        result = self.collect()
        self.assertEqual(result["status"], "source_unavailable")
        self.assertEqual(self.collect()["status"], "hour_limit")
        self.fetch.assert_called_once()
        self.assertNotIn("private details", str(result))

    def test_end_of_stream_no_backfill(self):
        self.response = {"next_change_id": self.hour, "markets": []}
        self.assertEqual(self.collect()["status"], "end_of_stream")
        self.assertEqual(self.collect()["status"], "end_of_stream")
        self.fetch.assert_called_once()

    def test_wrong_league_is_unknown(self):
        self.response["markets"] = [self.market("divine", 1, 999, league="Other")]
        result = self.collect()
        self.assertEqual(result["status"], "no_matching_market")
        self.assertEqual(result["rates"], [])

    def test_duplicate_market_rejected(self):
        self.response["markets"].append(self.market("divine", 1, 200))
        self.assertEqual(self.collect()["status"], "invalid_response")

    def test_wrong_hour_and_nonpositive_volume(self):
        self.response["next_change_id"] += 1
        self.assertEqual(self.collect()["status"], "invalid_response")
        self.now += 3600
        self.response["next_change_id"] = 75600
        self.response["markets"][0]["volume_traded"][IDS["divine"]] = True
        self.assertEqual(self.collect()["status"], "invalid_response")

    def test_json_and_redirect_fail_closed(self):
        with self.assertRaisesRegex(SourceError, "invalid_response"):
            _unique_keys([("x", 1), ("x", 2)])
        with self.assertRaisesRegex(SourceError, "invalid_response"):
            _bad_constant("NaN")
        self.assertIsNone(_NoRedirect().redirect_request(None, None, 302, "", {}, "https://elsewhere.invalid"))

    def test_default_transport_not_called_without_grant(self):
        with patch("ai_reference_currency.build_opener") as opener:
            collector = CurrencyCollector("a"*40, self.agent, clock=lambda: self.now)
            with self.assertRaisesRegex(SourceError, "approval_required"):
                collector.collect(object(), self.scope)
            opener.assert_not_called()


if __name__ == "__main__":
    unittest.main()
