"""Offline private currency channel tests; injected transport only."""
import json
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from ai_reference_currency import CurrencyCollector, IDS, SOURCE
from ai_reference_currency_session import (CurrencySession, process, request, AGENT_ENV,
                                           PERMISSION_ENV, READY_ENV, SourceError)
from ai_reference_session import ReferenceSession


class SessionTests(unittest.TestCase):
    def setUp(self):
        self.now = 72123
        self.commit = "a"*40
        self.scope = {"sourceCommit": self.commit, "inputSHA256": "b"*64,
                      "referenceInputSHA256": "c"*64, "league": "Fixture",
                      "realm": "pc", "patch": "3.30.0", "treeVersion": "3_29"}
        self.agent = "OAuth fixture/1.0 (contact: fixture@example.invalid)"
        self.doc = {"version": 1, "job": 1, "scope": self.scope, "source": SOURCE,
                    "approvedAt": self.now, "hour": 68400,
                    "intent": "user_confirmed_one_public_currency_request"}
        a, b = IDS["divine"], IDS["chaos"]
        self.fetch = Mock(return_value={"next_change_id": 72000, "markets": [
            {"league": "Fixture", "market_id": a+"|"+b, "market_pair": [a,b],
             "volume_traded": {a: 2, b: 400}}]})
        self.collector = CurrencyCollector(self.commit, self.agent, fetch=self.fetch,
                                           clock=lambda: self.now)

    def raw(self):
        return json.dumps(self.doc).encode()

    def process(self, collector=True):
        return process(self.raw(), 1, self.commit,
                       self.collector if collector else None, clock=lambda: self.now)

    def test_valid_confirmed_scope(self):
        out = self.process()
        self.assertEqual(out["status"], "returned")
        self.assertEqual(out["receipt"]["scope"], self.scope)
        self.assertEqual(out["receipt"]["rates"][0]["quoteVolume"], 400)
        self.fetch.assert_called_once()
        self.assertNotIn(self.scope["inputSHA256"], self.fetch.call_args.args[0])
        self.assertNotIn(self.agent, json.dumps(out))

    def test_no_provider_no_call(self):
        self.assertEqual(self.process(False)["reason"], "provider_unconfigured")
        self.fetch.assert_not_called()

    def test_missing_consent(self):
        self.doc.pop("intent")
        self.assertEqual(self.process()["reason"], "request_invalid")
        self.fetch.assert_not_called()

    def test_extra_fields(self):
        self.doc["xml"] = "private"
        self.assertEqual(self.process()["reason"], "request_invalid")
        self.fetch.assert_not_called()

    def test_expired_and_wrong_hour(self):
        self.doc["approvedAt"] -= 61
        self.assertEqual(self.process()["reason"], "request_invalid")
        self.doc["approvedAt"] = self.now
        self.doc["hour"] -= 3600
        self.assertEqual(self.process()["reason"], "request_invalid")
        self.fetch.assert_not_called()

    def test_wrong_commit_and_job(self):
        self.scope["sourceCommit"] = "d"*40
        self.assertEqual(self.process()["reason"], "scope_invalid")
        self.scope["sourceCommit"] = self.commit
        self.doc["job"] = 2
        self.assertEqual(self.process()["reason"], "request_invalid")
        self.fetch.assert_not_called()

    def test_duplicate_json_and_size(self):
        for data in (b'{"version":1,"version":1}', b"x"*4097):
            with self.assertRaises(SourceError):
                request(data, 1, self.commit, self.now)
        self.fetch.assert_not_called()

    def test_session_disabled_by_default(self):
        with tempfile.TemporaryDirectory() as d:
            factory = Mock()
            for env in ({}, {AGENT_ENV: self.agent}, {PERMISSION_ENV: "yes"}):
                session = CurrencySession(d, self.commit, environ=env, factory=factory)
                session.start()
                self.assertFalse(session.ready)
                session.close()
            factory.assert_not_called()

    def test_invalid_agent_disabled(self):
        with tempfile.TemporaryDirectory() as d:
            session = CurrencySession(d, self.commit, environ={PERMISSION_ENV:"1",AGENT_ENV:""})
            session.start()
            self.assertFalse(session.ready)
            session.close()

    def test_worker_consumes_once_and_closes(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            clock = int(time.time())
            hour = clock//3600*3600-3600
            self.doc.update(approvedAt=clock, hour=hour)
            self.now = clock
            self.fetch.return_value["next_change_id"] = hour+3600
            session = CurrencySession(root,self.commit,
                                      environ={PERMISSION_ENV:"1",AGENT_ENV:self.agent},
                                      factory=lambda *_:self.collector)
            try:
                session.start()
                self.assertTrue(session.ready)
                self.fetch.assert_not_called()
                draft = root/"currency-1.tmp"
                draft.write_bytes(self.raw())
                draft.rename(root/"currency-1.json")
                final = root/"currency-result-1.json"
                deadline = time.monotonic()+5
                while not final.exists() and time.monotonic()<deadline:
                    time.sleep(.05)
                self.assertTrue(final.exists())
                self.assertEqual(json.loads(final.read_bytes())["status"],"returned")
                self.assertFalse((root/"currency-1.json").exists())
                self.fetch.assert_called_once()
            finally:
                session.close()
            self.assertFalse(session.ready)

    def test_launcher_child_environment_scrubbed(self):
        with tempfile.TemporaryDirectory() as d:
            ref = ReferenceSession(d,d)
            with patch.dict("os.environ",{AGENT_ENV:self.agent,PERMISSION_ENV:"1",READY_ENV:"1"}):
                env = ref.environment()
                self.assertNotIn(AGENT_ENV,env)
                self.assertNotIn(PERMISSION_ENV,env)
                self.assertNotIn(READY_ENV,env)
                ref.directory = Path(d)
                ref.commit = self.commit
                ref.currency = Mock(ready=True)
                self.assertEqual(ref.environment()[READY_ENV],"1")
                self.assertNotIn(AGENT_ENV,ref.environment())


if __name__ == "__main__":
    unittest.main()
