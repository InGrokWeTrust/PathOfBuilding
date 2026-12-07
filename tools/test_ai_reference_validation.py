"""Offline validation-summary and local report handoff tests."""
import copy
import json
from pathlib import Path
import tempfile
import unittest

from ai_reference_validation import validate, collect, read_file, REPORT, STAGES, validate_progress, read_progress


class ValidationTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name)
        self.directory=self.root/"reference-session-fixture"
        self.directory.mkdir()
        self.commit="a"*40
        self.now=1000000
        self.value={"version":1,"status":"complete","reason":"none","sourceCommit":self.commit,
                    "inputSHA256":"b"*64,"startedAt":self.now-10,"finishedAt":self.now,
                    "benchmarkDPS":100,"benchmarkEHP":200,"authoritativeTargets":False,
                    "marketConfirmed":0,"recommendationEligible":0,
                    "inventory":{"total":2,"deferred":0,"pending":0,"critical":1},
                    "variantResults":[]}
        for stage in STAGES:
            self.value[stage]={"attempted":0,"measured":0,"cached":0,"zeroDPS":0,"unavailable":0}

    def validate(self):
        return validate(self.value,self.commit,self.now)

    def write(self):
        (self.directory/"validation-report.json").write_text(json.dumps(self.value),encoding="utf-8")

    def progress(self,**changes):
        v={"version":1,"status":"modifiers","sourceCommit":self.commit,"inputSHA256":"b"*64,
           "startedAt":self.now-20,"observedAt":self.now,"steps":20,"batchAttempted":2,"batchTotal":16,
           "modifierRows":18,"modifierInventory":72,"cachedCoverage":12,
           "authoritativeTargets":False,"marketConfirmed":0}
        v.update(changes)
        return v

    def write_progress(self,slot,value):
        (self.directory/f"validation-progress-{slot}.json").write_text(json.dumps(value),encoding="utf-8")

    def test_progress_newest_slot(self):
        self.write_progress(1,self.progress(observedAt=self.now-1,steps=19))
        self.write_progress(2,self.progress())
        self.assertEqual(read_progress(self.root,self.commit,self.now),self.progress())

    def test_progress_invalid_identity_and_counts(self):
        for k,v in (("sourceCommit","c"*40),("marketConfirmed",1),("authoritativeTargets",True),
                    ("modifierRows",73),("batchAttempted",17),("observedAt",self.now+61),("raw","private")):
            with self.assertRaises(ValueError):
                validate_progress(self.progress(**{k:v}),self.commit,self.now)

    def test_progress_stale_and_terminal(self):
        self.write_progress(1,self.progress())
        self.assertIsNone(read_progress(self.root,self.commit,self.now+61))
        self.write_progress(2,self.progress(status="complete"))
        self.assertEqual(read_progress(self.root,self.commit,self.now+61)["status"],"complete")
        self.assertIsNone(read_progress(self.root,self.commit,self.now+3601))

    def test_progress_bad_slot_preserves_other(self):
        self.write_progress(1,self.progress())
        (self.directory/"validation-progress-2.json").write_text('{"version":1,"version":1}',encoding="utf-8")
        self.assertEqual(read_progress(self.root,self.commit,self.now),self.progress())
        self.assertIsNone(read_progress(self.root,"c"*40,self.now))

    def test_valid_report(self):
        self.assertEqual(self.validate(),self.value)
        self.value["variantResults"]={}
        self.assertEqual(self.validate()["variantResults"],[])

    def test_identity_and_authority_rejected(self):
        for key,bad in (("sourceCommit","c"*40),("inputSHA256","oops"),("authoritativeTargets",True),
                        ("marketConfirmed",1),("recommendationEligible",1),("raw","private"),("benchmarkDPS",0)):
            old=copy.deepcopy(self.value)
            self.value[key]=bad
            with self.assertRaises(ValueError):
                self.validate()
            self.value=old

    def test_pending_and_count_mismatch(self):
        self.value["inventory"]["pending"]=1
        with self.assertRaises(ValueError):
            self.validate()
        self.value["status"]="blocked";self.value["reason"]="experiment_blocked"
        self.assertEqual(self.validate()["status"],"blocked")
        self.value["equipment"]["cached"]=1
        with self.assertRaises(ValueError):
            self.validate()

    def test_zero_dps_variant_is_diagnostic_only(self):
        self.value["variants"].update(attempted=1,zeroDPS=1)
        self.value["variantResults"]=[{"slot":"Boots","name":"Fixture","status":"native_unavailable","cached":False,"zeroDPS":True}]
        self.assertEqual(self.validate()["variants"]["zeroDPS"],1)
        self.value["variantResults"][0]["cached"]=True
        with self.assertRaises(ValueError):
            self.validate()

    def test_variant_numeric_evidence(self):
        self.value["variants"].update(attempted=1,measured=1,cached=1)
        self.value["variantResults"]=[{"slot":"Boots","name":"Fixture","status":"performance_loss","cached":True,"dps":99,"ehp":199}]
        self.assertEqual(self.validate()["variantResults"][0]["dps"],99)
        self.value["variantResults"][0]["ehp"]=0
        with self.assertRaises(ValueError):
            self.validate()

    def test_mechanical_evidence_counts(self):
        self.value["variants"].update(attempted=1,zeroDPS=1)
        self.value["variantResults"]=[{"slot":"Boots","name":"Fixture","status":"native_unavailable","cached":False,"zeroDPS":True,
                                       "mechanical":{"required":3,"matched":2,"criticalMissing":1}}]
        self.assertEqual(self.validate()["variantResults"][0]["mechanical"]["criticalMissing"],1)
        self.value["variantResults"][0]["mechanical"]["criticalMissing"]=2
        with self.assertRaises(ValueError):
            self.validate()

    def test_collect_and_persist(self):
        self.write()
        self.assertTrue(collect(self.directory,self.root,self.commit,self.now))
        self.assertEqual(read_file(self.root/REPORT,self.commit,self.now),self.value)
        self.assertNotIn("path",json.loads((self.root/REPORT).read_bytes()))

    def test_reject_wrong_directory_stale_and_invalid_report(self):
        self.write()
        self.assertFalse(collect(self.directory,self.root,"c"*40,self.now))
        self.assertFalse(collect(self.directory,self.root,self.commit,self.now+3601))
        self.assertFalse(collect(self.directory,self.root/"other",self.commit,self.now))
        self.value["marketConfirmed"]=1
        self.write()
        self.assertFalse(collect(self.directory,self.root,self.commit,self.now))
        self.assertFalse((self.root/REPORT).exists())

    def test_bad_json_and_duplicate_keys(self):
        path=self.directory/"validation-report.json"
        path.write_text('{"version":1,"version":1}',encoding="utf-8")
        self.assertFalse(collect(self.directory,self.root,self.commit,self.now))
        path.write_text("x"*32769,encoding="utf-8")
        self.assertFalse(collect(self.directory,self.root,self.commit,self.now))


if __name__=="__main__":
    unittest.main()
