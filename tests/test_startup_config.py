from pathlib import Path
import unittest


PUBLISH = Path(__file__).resolve().parents[1]


class StartupConfigOwnershipTests(unittest.TestCase):
    def test_postinstall_leaves_retained_startup_config_to_the_updater(self):
        for hook in ("deb_pkg/buckyos_postinstall", "rpm_pkg/buckyos_postinstall",
                     "macos_pkg/scripts/buckyos_postinstall", "win_pkg/scripts/buckyos_postinstall.ps1"):
            with self.subTest(hook=hook):
                self.assertNotIn("start_config.json", (PUBLISH / hook).read_text())
