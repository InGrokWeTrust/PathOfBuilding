"""Offline contract tests; no native runtime or reference file required."""
import math
import gzip
import zlib
import tempfile
import unittest
from pathlib import Path

from ai_reference_probe import (METRICS, ProbeError, inflate_bytes, inflate_files,
                                read_xml, validate_report, worker_exit_code)


class ReferenceProbeTests(unittest.TestCase):
    def valid(self):
        stats = dict.fromkeys(METRICS, 1)
        stats["AIAssessmentPreservation"] = 7
        stats["AIGemResourceActivationMet"] = stats["AIGemResourceStatus"] = -1
        return {"version": 1, "status": "probe_ok", "mode": "EFFECTIVE", "level": 78, "metrics": stats,
                "context": {"version": 1, "status": "unavailable"}, "resources": {},
                "mechanics": {"version": 1, "complete": 0, "rows": [], "fixturePassed": 45, "fixtureTotal": 45},
                "dependencies": {"version": 1, "status": "unavailable", "reason": "not_captured"}}

    def test_assessment_failure_diagnostics(self):
        for phase in ("assessment_preservation", "assessment_zero_dps",
                      "assessment_native_mismatch", "assessment_native_exception"):
            report = {"version": 1, "status": "probe_failed", "phase": phase, "line": 0}
            self.assertEqual(validate_report(report), report)
            with self.assertRaises(ProbeError):
                validate_report(dict(report, metrics={"CombinedDPS": 0}))
        report = self.valid()
        report["metrics"]["CombinedDPS"] = 0
        with self.assertRaises(ProbeError):
            validate_report(report)

    def test_valid(self):
        self.assertEqual(validate_report(self.valid())["level"], 78)

    def test_resource_diagnostics(self):
        report = self.valid()
        report["resources"] = {"ManaCost": 24, "ManaCostPayablePool": 12, "AIManaAllRatesCombatMargin": -4}
        self.assertEqual(validate_report(report)["resources"]["ManaCost"], 24)
        for invalid in ({"raw": 1}, {"ManaCost": math.inf}, {"ManaCost": True}, {"ManaCost": "24"}):
            report["resources"] = invalid
            with self.assertRaises(ProbeError):
                validate_report(report)

    def test_reference_socket_diagnostics(self):
        report = self.valid()
        report["resources"] = {"AIRefSocketBodyArmourStatus": 0, "AIRefSocketBodyArmourNeedG": 3,
                               "AIRefSocketBodyArmourHaveG": 1, "AIRefSocketBodyArmourFrom": 1,
                               "AIRefSocketBodyArmourTo": 2, "AIReferenceConfiguredResourceStatus": 1}
        self.assertEqual(validate_report(report)["resources"]["AIRefSocketBodyArmourTo"], 2)
        report["resources"]["AIRefSocketUnknownSlotStatus"] = 1
        with self.assertRaises(ProbeError):
            validate_report(report)

    def test_melee_resource_evidence(self):
        report = self.valid()
        row = {"skill": "Fixture melee attack", "main": 1, "activation": 1, "manaReason": 2,
               "manaException": 1, "sourceSlot": 2, "unsupported": 0, "triggered": 0,
               "ManaCost": 73, "ManaCostPayablePool": 46, "ManaPerSecondCost": 259.33,
               "LifeCost": 0, "LifeUnreserved": 100, "LifePerSecondCost": 0}
        report["mechanics"].update(complete=1, rows=[row])
        report["metrics"]["AIGemResourceActivationMet"] = 1
        self.assertEqual(validate_report(report)["mechanics"]["rows"][0]["sourceSlot"], 2)
        for key, invalid in (("sourceSlot", 0), ("manaException", 0), ("manaReason", 1),
                             ("ManaCost", math.inf), ("ManaCostPayablePool", 73),
                             ("LifeCost", 100), ("unsupported", 1), ("skill", "x" * 161),
                             ("activation", True), ("raw", 1)):
            broken = dict(row, **{key: invalid})
            report["mechanics"]["rows"] = [broken]
            with self.assertRaises(ProbeError):
                validate_report(report)
        report["mechanics"]["rows"] = [row]
        report["mechanics"]["complete"] = 0
        with self.assertRaises(ProbeError):
            validate_report(report)
        report["mechanics"]["complete"] = 1
        report["metrics"]["AIResourceCalculatedCount"] = 0
        with self.assertRaises(ProbeError):
            validate_report(report)
        report["metrics"]["AIResourceCalculatedCount"] = 1
        report["mechanics"]["fixturePassed"] = 44
        with self.assertRaises(ProbeError):
            validate_report(report)

    def test_context_contract(self):
        report = self.valid()
        report["context"] = {"version": 1, "status": "captured", "assumptions": "{fixture}",
                             "skill": "Smite", "part": 1, "enemyLevel": 84, "enemyBoss": "Pinnacle",
                             "flasks": 3, "power": 2, "frenzy": 3, "endurance": 4, "rage": 20}
        self.assertEqual(validate_report(report)["context"]["skill"], "Smite")
        for key, invalid in (("assumptions", ""), ("enemyLevel", 101), ("flasks", 6), ("rage", math.inf)):
            previous = report["context"][key]
            report["context"][key] = invalid
            with self.assertRaises(ProbeError):
                validate_report(report)
            report["context"][key] = previous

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

    def test_counterfactual_failure_phases_do_not_relax_success(self):
        for phase in ("assessment_no_baseline", "assessment_missing_metrics", "assessment_nonpositive"):
            report = {"version": 1, "status": "probe_failed", "phase": phase,
                      "line": 12, "module": "AIReferenceWorker.lua"}
            self.assertEqual(validate_report(report), report)
            with self.assertRaises(ProbeError):
                validate_report(dict(report, metrics={"CombinedDPS": 0}))
        for metric in ("CombinedDPS", "TotalEHP"):
            for value in (0, -1):
                report = self.valid()
                report["metrics"][metric] = value
                with self.assertRaises(ProbeError):
                    validate_report(report)

    def test_inflate_zlib_and_gzip_exact(self):
        raw = bytes(range(256)) * 50
        for encoded in (zlib.compress(raw), gzip.compress(raw)):
            self.assertEqual(inflate_bytes(encoded), raw)

    def test_inflate_bounded(self):
        with self.assertRaises(ProbeError):
            inflate_bytes(zlib.compress(b"x" * 1024), limit=1023)
        self.assertEqual(inflate_bytes(zlib.compress(b"x" * 1024), limit=1024), b"x" * 1024)

    def test_inflate_invalid_or_incomplete(self):
        encoded = zlib.compress(b"native jewel table")
        for bad in (b"", b"not compressed", encoded[:-1], encoded + b"extra"):
            with self.assertRaises(ProbeError):
                inflate_bytes(bad)

    def test_streamed_jewel_parts(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            raw = bytes(range(256)) * 10000
            encoded = zlib.compress(raw)
            a, b, out = root / "a", root / "b", root / "out"
            a.write_bytes(encoded[:17])
            b.write_bytes(encoded[17:])
            self.assertEqual(inflate_files([a, b], out), len(raw))
            self.assertEqual(out.read_bytes(), raw)
            with self.assertRaises(ProbeError):
                inflate_files([a], root / "truncated")
            with self.assertRaises(ProbeError):
                inflate_files([a, b], root / "limited", limit=len(raw)-1)
            b.write_bytes(encoded[17:] + b"extra")
            with self.assertRaises(ProbeError):
                inflate_files([a, b], root / "extra")

    def test_bounded_worker_exit(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            self.assertEqual(worker_exit_code(root, -1073741819), "worker_exit_starting_c0000005")
            (root / "worker-stage.txt").write_text("lua", encoding="ascii")
            self.assertEqual(worker_exit_code(root, 1), "worker_exit_lua_00000001")
            (root / "worker-stage.txt").write_text("private path", encoding="ascii")
            self.assertEqual(worker_exit_code(root, 0), "worker_exit_starting_00000000")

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
