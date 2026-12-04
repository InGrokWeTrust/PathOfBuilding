"""Local reference-channel tests, without starting the native worker."""
import hashlib
from pathlib import Path
import tempfile
import unittest

from ai_reference_probe import METRICS
from ai_reference_session import receipt


class ReferenceSessionTests(unittest.TestCase):
    def test_bound_receipt(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory) / "job-1.xml"
            raw = b"<PathOfBuilding/>"
            p.write_bytes(raw)
            commit = "a" * 40
            metrics = dict.fromkeys(METRICS, 1)
            metrics["AIAssessmentPreservation"] = 7
            metrics["AIGemResourceActivationMet"] = metrics["AIGemResourceStatus"] = -1
            value = {"version": 1, "status": "probe_ok", "level": 78, "mode": "EFFECTIVE",
                     "metrics": metrics, "context": {"version": 1, "status": "unavailable"}, "resources": {},
                     "mechanics": {"version": 1, "complete": 0, "rows": [], "fixturePassed": 45, "fixtureTotal": 45},
                     "dependencies": {"version": 1, "status": "unavailable", "reason": "not_captured"},
                     "sourceCommit": commit, "inputBytes": len(raw),
                     "inputSHA256": hashlib.sha256(raw).hexdigest(), "authoritativeTargets": False}
            result = receipt(1, p, commit, lambda *_: value)
            self.assertEqual(result["status"], "probe_ok")
            self.assertEqual(result["job"], 1)
            self.assertFalse(result["authoritativeTargets"])
            self.assertNotIn("path", result)
            self.assertNotIn("raw", result)
            self.assertEqual(result["mechanics"], value["mechanics"])
            self.assertEqual(result["dependencies"], value["dependencies"])
            self.assertEqual(receipt(1, p, commit, lambda *_: dict(value, dependencies={"raw": 1}))["phase"], "report_schema")
            self.assertEqual(receipt(1, p, commit, lambda *_: {k: v for k, v in value.items() if k != "dependencies"})["phase"], "report_schema")
            self.assertEqual(receipt(1, p, commit, lambda *_: dict(value, mechanics={"raw": 1}))["phase"], "report_schema")
            for key, invalid in [("sourceCommit", "b"*40), ("inputSHA256", "0"*64),
                                 ("inputBytes", 1), ("authoritativeTargets", True)]:
                broken = dict(value, **{key: invalid})
                self.assertEqual(receipt(1, p, commit, lambda *_: broken)["status"], "failed")
            def changed(*_):
                p.write_bytes(raw + b" ")
                return value
            self.assertEqual(receipt(1, p, commit, changed)["status"], "failed")

    def test_native_failure_location(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory) / "job-1.xml"
            raw = b"<PathOfBuilding/>"
            p.write_bytes(raw)
            commit = "a"*40
            value = {"version": 1, "status": "probe_failed", "phase": "load_prompt", "line": 123,
                     "module": "Build.lua", "sourceCommit": commit, "inputBytes": len(raw),
                     "inputSHA256": hashlib.sha256(raw).hexdigest(), "authoritativeTargets": False}
            self.assertEqual(receipt(1, p, commit, lambda *_: value),
                             {"version": 1, "job": 1, "status": "failed", "phase": "load_prompt",
                              "line": 123, "module": "Build.lua"})
            value["module"] = "C:/private/Build.lua"
            self.assertEqual(receipt(1, p, commit, lambda *_: value)["phase"], "report_schema")

    def test_exception_is_bounded(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory) / "job-1.xml"
            p.write_bytes(b"<PathOfBuilding/>")
            def fail(*_):
                raise RuntimeError("private detail")
            self.assertEqual(receipt(1, p, "a"*40, fail), {"version": 1, "job": 1, "status": "failed"})


if __name__ == "__main__":
    unittest.main()
