"""Offline private economy service and mirror regression checks."""
import base64
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock

from ai_reference_economy import EconomyError, HOST
from ai_reference_economy_service import refresh, STATE, SNAPSHOT
from ai_reference_economy_mirror import (download, validate_snapshot, EconomyMirror,
    ENABLED_ENV, REPO_ENV, REMOTE_PATH, repository)


class ServiceTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name)
        self.now=72000
        self.mode=200
        self.fetch=Mock(side_effect=self.response)
        self.identity="Fixture/1.0 (contact: fixture@example.invalid)"

    def response(self,url,agent,etag):
        # Network substitute only. No requests leave the test.
        self.assertTrue(url.startswith(HOST+"/"))
        self.assertTrue((self.root/STATE).is_file())
        pending=json.loads((self.root/STATE).read_text())
        self.assertGreaterEqual(pending["nextAttempt"][url],self.now+900)
        if self.mode!=200:
            return self.mode,{"Cache-Control":"max-age=900","ETag":'"fixture"'},None
        if url.endswith("/leagues"):
            payload=[{"id":"fixture","name":"Fixture","extra":"discard"}]
        elif "/item/" in url:
            payload={"lines":[],"rawExtra":"discard"}
        else:
            payload={"lines":[{"currencyTypeName":"Divine Orb","chaosEquivalent":200,"privateExtra":"discard"}]}
        return 200,{"Cache-Control":"max-age=900","ETag":'"fixture"'},payload

    def collect(self,enabled=True,league="Fixture"):
        return refresh(self.root,"fixture",league,self.identity,
                       enabled=enabled,fetch=self.fetch,clock=lambda:self.now)

    def test_disabled_never_fetches(self):
        with self.assertRaises(EconomyError):
            self.collect(False)
        self.fetch.assert_not_called()
        self.assertFalse((self.root/STATE).exists())

    def test_private_normalised_publication(self):
        out=self.collect()
        self.assertEqual(out["status"],"published_local_snapshot")
        self.assertEqual(self.fetch.call_count,5)
        self.assertEqual(json.loads((self.root/SNAPSHOT).read_text())["currency"],{"divine":200})
        self.assertNotIn("discard",(self.root/STATE).read_text())
        self.assertNotIn(self.identity,(self.root/STATE).read_text())

    def test_restart_reuses_cache(self):
        self.collect()
        self.now+=300
        self.collect()
        self.assertEqual(self.fetch.call_count,5)
        self.assertEqual(json.loads((self.root/SNAPSHOT).read_text())["validatedAt"],72000)

    def test_restart_conditional_fetch(self):
        self.collect()
        self.now+=900
        self.mode=304
        self.collect()
        self.assertEqual(self.fetch.call_count,10)
        self.assertTrue(all(c.args[2]=='"fixture"' for c in self.fetch.call_args_list[5:]))

    def test_429_latched_across_restart(self):
        self.mode=429
        for _ in range(2):
            with self.assertRaises(EconomyError):
                self.collect()
        self.assertEqual(self.fetch.call_count,1)
        self.assertTrue(json.loads((self.root/STATE).read_text())["blocked"])

    def test_unavailable_cooldown_and_previous_snapshot(self):
        self.collect()
        previous=(self.root/SNAPSHOT).read_bytes()
        self.now+=900
        self.mode=503
        for _ in range(2):
            with self.assertRaises(EconomyError):
                self.collect()
        self.assertEqual(self.fetch.call_count,6)
        self.assertEqual((self.root/SNAPSHOT).read_bytes(),previous)

    def test_scope_change_requires_new_state(self):
        self.collect()
        with self.assertRaises(EconomyError):
            self.collect(league="Other")
        self.assertEqual(self.fetch.call_count,5)

    def test_bad_state_fails_closed(self):
        (self.root/STATE).write_text('{"version":1,"version":1}')
        with self.assertRaises(EconomyError):
            self.collect()
        self.fetch.assert_not_called()


class MirrorTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name)
        self.repo="Fixture/private-economy"
        self.now=72000
        self.data={"version":1,"source":"poe_ninja_economy","leagueId":"fixture","league":"Fixture",
            "validatedAt":71999,"realm":"unverified","patch":"unverified","items":[],"currency":{"divine":200}}
        self.meta={"private":True,"visibility":"private","default_branch":"main",
                   "full_name":self.repo,"archived":False}
        self.get=Mock(side_effect=self.response)
        self.bad_digest=False

    def response(self,path):
        raw=json.dumps(self.data).encode()
        oid=hashlib.sha1(b"blob "+str(len(raw)).encode()+b"\0"+raw).hexdigest()
        base="repos/"+self.repo
        if path==base:
            return self.meta
        if path==base+"/contents/"+REMOTE_PATH+"?ref=main":
            return {"type":"file","path":REMOTE_PATH,"size":len(raw),"sha":oid}
        if path==base+"/git/blobs/"+oid:
            if self.bad_digest:
                raw=b"x"*len(raw)
            return {"sha":oid,"encoding":"base64","size":len(raw),
                    "content":base64.b64encode(raw).decode()}
        raise AssertionError(path)

    def mirror(self,enabled=True):
        return EconomyMirror(self.root,environ={ENABLED_ENV:"1" if enabled else "0",REPO_ENV:self.repo},
                             get=self.get,clock=lambda:self.now)

    def test_disabled_no_calls(self):
        self.assertFalse(self.mirror(False).poll())
        self.get.assert_not_called()

    def test_three_read_only_paths(self):
        self.assertTrue(self.mirror().poll())
        self.assertEqual(self.get.call_count,3)
        self.assertEqual(json.loads((self.root/SNAPSHOT).read_text()),self.data)

    def test_public_repo_rejected(self):
        self.meta["private"]=False
        self.assertFalse(self.mirror().poll())
        self.assertEqual(self.get.call_count,1)
        self.assertFalse((self.root/SNAPSHOT).exists())

    def test_wrong_repo_or_branch_rejected(self):
        self.meta["default_branch"]="other"
        self.assertFalse(self.mirror().poll())
        self.assertEqual(self.get.call_count,1)

    def test_bad_digest_rejected(self):
        self.bad_digest=True
        self.assertFalse(self.mirror().poll())
        self.assertFalse((self.root/SNAPSHOT).exists())

    def test_stale_snapshot_preserves_previous(self):
        self.assertTrue(self.mirror().poll())
        previous=(self.root/SNAPSHOT).read_bytes()
        self.now+=1801
        self.assertFalse(self.mirror().poll())
        self.assertEqual((self.root/SNAPSHOT).read_bytes(),previous)

    def test_invalid_fields_rejected(self):
        self.data["rawXML"]="unexpected"
        self.assertFalse(self.mirror().poll())

    def test_validates_items_and_currency(self):
        self.data["items"]=[{"id":1,"category":"UniqueWeapon","name":"Fixture","base":"Sword",
            "corruption":0,"links":0,"variant":"","chaos":10,"count":3,"listingCount":3}]
        self.assertEqual(validate_snapshot(self.data,self.now),self.data)
        self.data["items"].append(dict(self.data["items"][0]))
        with self.assertRaises(EconomyError):
            validate_snapshot(self.data,self.now)

    def test_production_mailbox_and_source_not_backend(self):
        for v in ("InGrokWeTrust/pob-trade-exchange","InGrokWeTrust/PathOfBuilding",
                  "user/../bad","https://github.com/a/b","a/.."):
            self.assertFalse(repository(v))

    def test_stop_no_network(self):
        mirror=self.mirror()
        mirror.close()
        self.assertFalse(mirror.poll())
        self.get.assert_not_called()


if __name__=="__main__":
    unittest.main()
