"""Offline contract tests; no native runtime or reference file required."""
import math
import tempfile
import unittest
from pathlib import Path

from ai_reference_probe import METRICS, ProbeError, read_xml, validate_report


class ReferenceProbeTests(unittest.TestCase):
    def valid(self):
        stats = dict.fromkeys(METRICS, 1)
        stats["AIAssessmentPreservation"] = 7
        return {"version": 1, "status": "probe_ok", "mode": "EFFECTIVE", "level": 78, "metrics": stats}

    def test_valid(self):
        self.assertEqual(validate_report(self.valid())["level"], 78)

    def test_missing_metric(self):
        report = self.valid()
        report["metrics"].pop("CombinedDPS")
        with self.assertRaises(ProbeError):
            validate_report(report)

    def test_nonfinite(self):
        report = self.valid()
        report["metrics"]["TotalEHP"] = math.inf
        with self.assertRaises(ProbeError):
            validate_report(report)

    def test_guard(self):
        report = self.valid()
        report["metrics"]["AIAssessmentPreservation"] = 6
        with self.assertRaises(ProbeError):
            validate_report(report)

    def test_unknown_field(self):
        report = self.valid()
        report["path"] = "not allowed"
        with self.assertRaises(ProbeError):
            validate_report(report)

    def test_failure_bounded(self):
        report = {"version": 1, "status": "probe_failed", "phase": "load", "line": 10}
        self.assertEqual(validate_report(report), report)
        report["phase"] = "arbitrary"
        with self.assertRaises(ProbeError):
            validate_report(report)

    def test_xml_dtd_denied(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "input.xml"
            path.write_bytes(b"<!DOCTYPE PathOfBuilding><PathOfBuilding/>")
            with self.assertRaises(ProbeError):
                read_xml(path)

    def test_exact_bytes(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "input.xml"
            raw = b"<PathOfBuilding/>\r\n"
            path.write_bytes(raw)
            self.assertEqual(read_xml(path), raw)


if __name__ == "__main__":
    unittest.main()
