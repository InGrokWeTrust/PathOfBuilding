"""Offline reference cache tests using real validated receipt schemas."""
import json
import sqlite3
from contextlib import closing
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

from ai_reference_cache import CalculationCache, digest, encode, CACHE_DIR, engine_identity, REVIEWED_EQUIVALENCE, REVIEWED_ADDITIONS, REVIEWED_ADDITION_EQUIVALENCE
from ai_reference_cache import REVIEWED_V22D_EQUIVALENCE, REVIEWED_V22D_ADDITIONS
from ai_reference_probe import METRICS


class CacheTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.path = self.root / "reference.xml"
        self.raw = b"<PathOfBuilding/>"
        self.path.write_bytes(self.raw)
        self.commit = "a"*40
        self.engine = "b"*64
        self.identity = Mock(side_effect=lambda *_: self.engine)
        self.cache = CalculationCache(self.root,self.root,self.commit,identity=self.identity)
        self.fresh = Mock(side_effect=self.receipt)

    def receipt(self,job,path,commit):
        raw = path.read_bytes()
        stats = dict.fromkeys(METRICS,1)
        stats["AIAssessmentPreservation"] = 7
        stats["AIGemResourceActivationMet"] = stats["AIGemResourceStatus"] = -1
        return {"version":1,"job":job,"status":"probe_ok","level":78,"mode":"EFFECTIVE",
                "metrics":stats,"context":{"version":1,"status":"unavailable"},"resources":{},
                "mechanics":{"version":1,"complete":0,"rows":[],"fixturePassed":45,"fixtureTotal":45},
                "dependencies":{"version":1,"status":"unavailable","reason":"not_captured"},
                "sourceCommit":commit,"inputBytes":len(raw),"inputSHA256":digest(raw),
                "authoritativeTargets":False}

    def calc(self,job=1):
        return self.cache.calculate(job,self.path,self.commit,self.fresh)

    def files(self):
        return list((self.root/CACHE_DIR).glob("*.json"))

    def test_first_run_stores_valid_receipt(self):
        result = self.calc()
        self.assertEqual(result["status"],"probe_ok")
        self.assertNotIn("cacheEvidence",result)
        self.assertEqual(len(self.files()),1)
        data=self.files()[0].read_text()
        self.assertNotIn(str(self.path),data)
        self.assertNotIn(self.raw.decode(),data)
        self.assertNotIn("minimumDPS",data)

    def test_reuses_after_restart_and_rebinds_job(self):
        self.calc()
        self.cache = CalculationCache(self.root,self.root,self.commit,identity=self.identity)
        result=self.calc(7)
        self.assertEqual(result["job"],7)
        self.assertEqual(result["cacheEvidence"],{"version":1,"engine":self.engine,
                                                 "producerCommit":self.commit})
        self.assertFalse(result["authoritativeTargets"])
        self.fresh.assert_called_once()

    def test_equivalent_engine_new_commit_preserves_origin(self):
        self.calc()
        origin=self.commit
        self.commit="c"*40
        self.cache=CalculationCache(self.root,self.root,self.commit,identity=self.identity)
        result=self.calc(3)
        self.assertEqual(result["sourceCommit"],self.commit)
        self.assertEqual(result["cacheEvidence"]["producerCommit"],origin)
        self.fresh.assert_called_once()

    def test_new_engine_invalidates(self):
        self.calc()
        self.engine="d"*64
        self.cache=CalculationCache(self.root,self.root,self.commit,identity=self.identity)
        self.assertNotIn("cacheEvidence",self.calc())
        self.assertEqual(self.fresh.call_count,2)
        self.assertEqual(len(self.files()),2)

    def test_changed_input_only_invalidates_changed_job(self):
        self.calc()
        self.path.write_bytes(self.raw+b" ")
        self.assertNotIn("cacheEvidence",self.calc(2))
        self.path.write_bytes(self.raw)
        self.assertIn("cacheEvidence",self.calc(3))
        self.assertEqual(self.fresh.call_count,2)

    def test_corruption_falls_back(self):
        self.calc()
        self.files()[0].write_text('{"payload":{},"checksum":"bad"}')
        self.assertNotIn("cacheEvidence",self.calc())
        self.assertEqual(self.fresh.call_count,2)

    def test_schema_invalid_even_with_valid_checksum(self):
        self.calc()
        p=self.files()[0]
        obj=json.loads(p.read_bytes())
        obj["payload"]["report"]["metrics"]["TotalEHP"]=-1
        obj["checksum"]=digest(encode(obj["payload"]))
        p.write_bytes(encode(obj))
        self.assertNotIn("cacheEvidence",self.calc())
        self.assertEqual(self.fresh.call_count,2)

    def test_failure_never_cached(self):
        self.fresh.side_effect=None
        self.fresh.return_value={"version":1,"job":1,"status":"failed"}
        self.assertEqual(self.calc()["status"],"failed")
        self.assertEqual(self.files(),[])

    def test_dirty_or_changed_engine_no_reuse(self):
        self.calc()
        self.identity.side_effect=ValueError("dirty")
        self.assertNotIn("cacheEvidence",self.calc())
        self.assertEqual(self.fresh.call_count,2)

    def test_input_changed_during_native_not_cached(self):
        def changed(job,path,commit):
            out=self.receipt(job,path,commit)
            path.write_bytes(self.raw+b" ")
            return out
        self.fresh.side_effect=changed
        self.calc()
        self.assertEqual(self.files(),[])

    def test_engine_changes_during_read_rejects_hit(self):
        self.calc()
        self.identity.side_effect=[self.engine,"f"*64,"f"*64]
        self.assertNotIn("cacheEvidence",self.calc())
        self.assertEqual(self.fresh.call_count,2)

    def test_entry_bound(self):
        with patch("ai_reference_cache.MAX_ENTRIES",2):
            for i in range(4):
                self.path.write_bytes(self.raw+str(i).encode())
                self.calc(i+1)
        self.assertEqual(len(self.files()),2)

    def test_current_commit_mismatch_fresh(self):
        self.calc()
        result=self.cache.calculate(2,self.path,"d"*40,self.fresh)
        self.assertNotIn("cacheEvidence",result)
        self.assertEqual(self.fresh.call_count,2)


    def test_archive_reuses_evicted_hot_receipt_after_restart(self):
        with patch("ai_reference_cache.MAX_ENTRIES",2):
            for i in range(4):
                self.path.write_bytes(self.raw+str(i).encode())
                self.calc(i+1)
        self.assertEqual(len(self.files()),2)
        self.cache=CalculationCache(self.root,self.root,self.commit,identity=self.identity)
        self.path.write_bytes(self.raw+b"0")
        hit=self.calc(8)
        self.assertEqual(hit["cacheEvidence"]["producerCommit"],self.commit)
        self.assertEqual(self.fresh.call_count,4)

    def test_archive_migrates_legacy_hot_receipt(self):
        self.cache.archive=None
        self.calc()
        self.cache=CalculationCache(self.root,self.root,self.commit,identity=self.identity)
        self.files()[0].unlink()
        self.assertIn("cacheEvidence",self.calc(2))
        self.fresh.assert_called_once()

    def test_archive_does_not_reuse_other_engine(self):
        self.calc()
        self.files()[0].unlink()
        self.engine="f"*64
        self.cache=CalculationCache(self.root,self.root,self.commit,identity=self.identity)
        self.assertNotIn("cacheEvidence",self.calc(2))
        self.assertEqual(self.fresh.call_count,2)
        with closing(sqlite3.connect(self.cache.archive.path)) as db, db:
            self.assertEqual(db.execute("SELECT count(*) FROM receipts").fetchone()[0],2)

    def test_archive_corrupt_receipt_falls_back(self):
        self.calc()
        self.files()[0].unlink()
        with closing(sqlite3.connect(self.cache.archive.path)) as db, db:
            db.execute("UPDATE receipts SET payload=?",(b'{"invalid":true}',))
        self.assertNotIn("cacheEvidence",self.calc(2))
        self.assertEqual(self.fresh.call_count,2)

    def test_archive_capacity_keeps_old_evidence(self):
        self.calc()
        with patch("ai_reference_cache.MAX_KNOWLEDGE_ENTRIES",1):
            self.path.write_bytes(self.raw+b" ")
            self.assertEqual(self.calc(2)["status"],"probe_ok")
        self.path.write_bytes(self.raw)
        for p in self.files():
            p.unlink()
        self.assertIn("cacheEvidence",self.calc(3))
        self.assertEqual(self.fresh.call_count,2)


class EngineEquivalenceTests(unittest.TestCase):
    def identity(self, commit, blobs, dirty=False):
        required = {"manifest.xml": "1"*40, "tools/ai_reference_probe.py":"2"*40,
                    "runtime/lua51.dll":"3"*40, "src/Modules/AIReferenceWorker.lua":"4"*40}
        required.update(blobs)
        listing = b"".join(("100644 blob "+sha+"\t"+path+"\0").encode("utf-8")
                           for path,sha in sorted(required.items()))
        def git(_checkout,*args):
            if args[0]=="rev-parse":
                return commit.encode()+b"\n"
            if args[0]=="status":
                return b" M src/modified.lua\n" if dirty else b""
            if args[0]=="ls-tree":
                return listing
            raise AssertionError(args)
        with patch("ai_reference_cache.git",side_effect=git):
            return engine_identity(Path("."),commit)

    def test_v22d_exact_orchestration_changes_preserve_identity(self):
        before={p:next(iter(m.values())) for p,m in REVIEWED_V22D_EQUIVALENCE.items()}
        after={p:next(iter(m)) for p,m in REVIEWED_V22D_EQUIVALENCE.items()}
        after.update(REVIEWED_V22D_ADDITIONS)
        self.assertEqual(self.identity("a"*40,before),self.identity("b"*40,after))
        for path in after:
            changed=dict(after,**{path:"f"*40})
            self.assertNotEqual(self.identity("a"*40,before),self.identity("b"*40,changed))
        self.assertNotEqual(self.identity("a"*40,before),
                            self.identity("b"*40,dict(after,**{"src/Modules/CalcSetup.lua":"f"*40})))

    def test_responsive_workspace_exact_projection(self):
        before={p:next(iter(m)) for p,m in REVIEWED_V22D_EQUIVALENCE.items()}
        before["src/Modules/AIReferenceValidation.lua"]=REVIEWED_V22D_ADDITIONS["src/Modules/AIReferenceValidation.lua"]
        after=dict(before)
        after["src/Classes/AIOptimiserTab.lua"]="b91cb2680bd64fbfbc991edae7fde8d4497e87b4"
        after["src/Modules/AIReferenceWorkspace.lua"]=REVIEWED_V22D_ADDITIONS["src/Modules/AIReferenceWorkspace.lua"]
        self.assertEqual(self.identity("a"*40,before),self.identity("b"*40,after))
        for path in ("src/Classes/AIOptimiserTab.lua","src/Modules/AIReferenceWorkspace.lua"):
            self.assertNotEqual(self.identity("a"*40,before),
                                self.identity("b"*40,dict(after,**{path:"f"*40})))

    def test_v12_v13_exact_reviewed_equivalence(self):
        self.assertEqual(len(REVIEWED_EQUIVALENCE),5)
        before,after={},{}
        for path,mapping in REVIEWED_EQUIVALENCE.items():
            self.assertTrue(mapping)
            new,old=next(iter(mapping.items()))
            self.assertTrue(all(v==old and k!=v for k,v in mapping.items()))
            before[path]=old
            after[path]=new
        self.assertEqual(self.identity("a"*40,before),self.identity("b"*40,after))

    def test_v14_exact_addition_and_alias_compatible(self):
        before={path:next(iter(mapping.values())) for path,mapping in REVIEWED_EQUIVALENCE.items()}
        after={path:list(mapping)[-1] for path,mapping in REVIEWED_EQUIVALENCE.items()}
        after.update(REVIEWED_ADDITIONS)
        self.assertEqual(self.identity("a"*40,before),self.identity("b"*40,after))

    def test_v16_exact_market_projection_compatible(self):
        before={path:next(iter(mapping.values())) for path,mapping in REVIEWED_EQUIVALENCE.items()}
        v14=dict(before)
        v14.update(REVIEWED_ADDITIONS)
        v16={path:list(mapping)[-1] for path,mapping in REVIEWED_EQUIVALENCE.items()}
        v16.update(REVIEWED_ADDITIONS)
        for path,mapping in REVIEWED_ADDITION_EQUIVALENCE.items():
            new,old=next(iter(mapping.items()))
            self.assertEqual(old,REVIEWED_ADDITIONS[path])
            self.assertNotEqual(new,old)
            v16[path]=new
        self.assertEqual(self.identity("a"*40,before),self.identity("b"*40,v14))
        self.assertEqual(self.identity("b"*40,v14),self.identity("c"*40,v16))

    def test_all_reviewed_market_projections_preserve_identity(self):
        baseline={path:next(iter(mapping.values())) for path,mapping in REVIEWED_EQUIVALENCE.items()}
        latest={path:list(mapping)[-1] for path,mapping in REVIEWED_EQUIVALENCE.items()}
        expected=self.identity("a"*40,baseline)
        for path,mapping in REVIEWED_ADDITION_EQUIVALENCE.items():
            for new,old in mapping.items():
                self.assertEqual(old,REVIEWED_ADDITIONS[path])
                self.assertNotEqual(new,old)
                candidate=dict(latest)
                candidate.update(REVIEWED_ADDITIONS)
                candidate[path]=new
                self.assertEqual(self.identity("b"*40,candidate),expected)
        self.assertGreaterEqual(sum(len(m) for m in REVIEWED_ADDITION_EQUIVALENCE.values()),2)

    def test_v18_comparable_projection_exact_identity(self):
        base={path:next(iter(mapping.values())) for path,mapping in REVIEWED_EQUIVALENCE.items()}
        latest={path:list(mapping)[-1] for path,mapping in REVIEWED_EQUIVALENCE.items()}
        latest.update(REVIEWED_ADDITIONS)
        for path,mapping in REVIEWED_ADDITION_EQUIVALENCE.items():
            latest[path]=list(mapping)[-1]
        self.assertEqual(self.identity("a"*40,base),self.identity("b"*40,latest))
        path="src/Modules/AIReferenceComparable.lua"
        self.assertEqual(latest[path],"cf3728d313b41cad013f3ecc57c84c55bf366ec6")
        latest[path]="f"*40
        self.assertNotEqual(self.identity("a"*40,base),self.identity("b"*40,latest))

    def test_v19_acquisition_projection_exact_identity(self):
        base={path:next(iter(mapping.values())) for path,mapping in REVIEWED_EQUIVALENCE.items()}
        latest={path:list(mapping)[-1] for path,mapping in REVIEWED_EQUIVALENCE.items()}
        latest.update(REVIEWED_ADDITIONS)
        for path,mapping in REVIEWED_ADDITION_EQUIVALENCE.items():
            latest[path]=list(mapping)[-1]
        self.assertEqual(self.identity("a"*40,base),self.identity("b"*40,latest))
        path="src/Modules/AIReferenceAcquisition.lua"
        self.assertEqual(latest[path],"61cc03a7d6f03c50316abc06838cb72915ee310a")
        latest[path]="f"*40
        self.assertNotEqual(self.identity("a"*40,base),self.identity("b"*40,latest))

    def v20_projection(self):
        # Pin the historical source projection, not insertion order in the
        # current allowlists. Later versions must not change this test input.
        return {
            "src/Modules/AIReferencePersistence.lua":"2a96625104c586760020135bc6dcc8d9db50fed6",
            "src/Classes/TradeQuery.lua":"92f290cc4729f857ee74c1fce980fc44184f4cfd",
            "src/Modules/AIReferenceContribution.lua":"c3d027f58f699b9ecaded81a91033ab486d24bf8",
            "src/Classes/AIOptimiserTab.lua":"21fa01aa74bdea877e54f97e5d0f9cbcbd9081ae",
            "src/Modules/AIReferenceMarket.lua":"cce0dfe111a2d5ab48cf8fefc6e5b68c7cd76738",
            "src/Modules/AIReferenceEconomy.lua":"7c85fb3c8ae81cd8e1558175c78a26adc00e60f9",
            "src/Modules/AIReferenceComparable.lua":"cf3728d313b41cad013f3ecc57c84c55bf366ec6",
            "src/Modules/AIReferenceAcquisition.lua":"61cc03a7d6f03c50316abc06838cb72915ee310a",
            "src/Modules/AIReferenceAlternatives.lua":"243d676b96400e7e5623a4133c6b12d1144d7020",
        }

    def assert_exact_projection(self, projection):
        base={path:next(iter(mapping.values())) for path,mapping in REVIEWED_EQUIVALENCE.items()}
        expected=self.identity("a"*40,base)
        self.assertEqual(expected,self.identity("b"*40,projection))
        # Every unknown blob must change the native engine identity, not just
        # the two or three paths touched in the named release.
        for path in projection:
            with self.subTest(path=path):
                changed=dict(projection)
                changed[path]="f"*40
                self.assertNotEqual(expected,self.identity("b"*40,changed))

    def test_v20_catalogue_discovery_preserves_exact_native_identity(self):
        self.assert_exact_projection(self.v20_projection())

    def test_v21_modifier_experiments_preserve_exact_native_identity(self):
        projection=self.v20_projection()
        projection["src/Modules/AIReferenceModifiers.lua"]="ab893c2e13e3a2f99b48f3e0b8d4ee85e2f77a26"
        projection["src/Classes/AIOptimiserTab.lua"]="40012242f8532b9ae5a4f21f791109c6e552bce3"
        self.assert_exact_projection(projection)
        self.assertEqual(self.identity("b"*40,self.v20_projection()),self.identity("c"*40,projection))

    def test_unknown_market_addition_invalidates(self):
        before={}
        after={path:"f"*40 for path in REVIEWED_ADDITIONS}
        self.assertNotEqual(self.identity("a"*40,before),self.identity("b"*40,after))

    def test_unknown_blob_is_not_aliased(self):
        before={path:next(iter(mapping.values())) for path,mapping in REVIEWED_EQUIVALENCE.items()}
        changed=dict(before)
        changed[next(iter(changed))]="f"*40
        self.assertNotEqual(self.identity("a"*40,before),self.identity("b"*40,changed))

    def test_native_data_changes_invalidate(self):
        self.assertNotEqual(self.identity("a"*40,{"src/Data/fixture.lua":"a"*40}),
                            self.identity("b"*40,{"src/Data/fixture.lua":"b"*40}))

    def test_dirty_sources_rejected(self):
        with self.assertRaises(ValueError):
            self.identity("a"*40,{},dirty=True)

if __name__=="__main__":
    unittest.main()
