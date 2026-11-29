"""Unit tests for the source-only PoB update policy (no network or live changes)."""
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from ai_pob_update import UpdateError, allowed_paths, update_after_close, wait_for_pob_close


class UpdatePolicyTests(unittest.TestCase):
    def test_source_paths_allowed(self):
        self.assertTrue(allowed_paths(["src/Modules/Calcs.lua", "tools/ai_pob_update.py"]))

    def test_runtime_and_settings_rejected(self):
        for path in ("runtime/Path{space}of{space}Building.exe", "Settings.xml", "Builds/Juggernaut.xml", ".gitignore"):
            with self.subTest(path=path):
                self.assertFalse(allowed_paths([path]))

    def test_path_traversal_rejected(self):
        self.assertFalse(allowed_paths(["src/../outside.lua"]))
        self.assertFalse(allowed_paths(["src//Calcs.lua"]))
        self.assertFalse(allowed_paths([]))

    def test_mixed_changes_rejected(self):
        self.assertFalse(allowed_paths(["src/Modules/Calcs.lua", "runtime/test.exe"]))

    def test_disabled_does_not_run_commands(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with patch("ai_pob_update.run") as command:
                self.assertEqual(update_after_close(root, root), "disabled")
                command.assert_not_called()

    def test_transient_pob_process(self):
        with patch("ai_pob_update.pob_closed", side_effect=[UpdateError("pob_still_running"), None]) as check, \
             patch("ai_pob_update.time.monotonic", side_effect=[0, 1]), \
             patch("ai_pob_update.time.sleep") as sleep:
            wait_for_pob_close(Path("."), timeout=20)
            self.assertEqual(check.call_count, 2)
            sleep.assert_called_once_with(1)

    def test_persistent_pob_process(self):
        with patch("ai_pob_update.pob_closed", side_effect=UpdateError("pob_still_running")), \
             patch("ai_pob_update.time.monotonic", side_effect=[0, 20]), \
             patch("ai_pob_update.time.sleep") as sleep:
            with self.assertRaisesRegex(UpdateError, "pob_still_running"):
                wait_for_pob_close(Path("."), timeout=20)
            sleep.assert_not_called()

    def test_process_check_failure_not_ignored(self):
        with patch("ai_pob_update.pob_closed", side_effect=UpdateError("process_check_failed")), \
             patch("ai_pob_update.time.sleep") as sleep:
            with self.assertRaisesRegex(UpdateError, "process_check_failed"):
                wait_for_pob_close(Path("."))
            sleep.assert_not_called()


if __name__ == "__main__":
    unittest.main()
