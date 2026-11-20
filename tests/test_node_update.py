import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


PUBLISH = Path(__file__).resolve().parents[1]


@unittest.skipUnless(sys.platform.startswith("linux"), "Linux native package hook")
class LinuxNodeUpdateTests(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location("node_update", PUBLISH / "deb_pkg/node_update.py")
        self.hook = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.hook)
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)
        self.root = self.work / "installed"
        self.root.mkdir()
        (self.root / "retained").write_text("original")
        self.log = self.work / "service.log"
        self.build = "0.7.0+build261119"
        self.pending = Path(str(self.root) + ".offline-pending")
        self.hold = Path(str(self.root) + ".offline-hold")
        updater = self.work / "node_updater"
        updater.write_text("""#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
if sys.argv[1] == "--version":
    print(os.environ["FIXTURE_BUILD"])
    sys.exit()
phase = sys.argv[1]
data = json.loads(os.environ["FIXTURE_REPORTS"])[phase]
with open(os.environ["FIXTURE_LOG"], "a") as out:
    print(phase, file=out)
if data.get("write", True):
    result = Path(sys.argv[sys.argv.index("--result")+1])
    result.write_text(json.dumps(dict(target_build=os.environ["FIXTURE_BUILD"], **data)))
sys.exit(data.get("code", 0))
""")
        updater.chmod(0o755)
        systemctl = self.work / "systemctl"
        systemctl.write_text('#!/bin/sh\necho "$*" >> "$FIXTURE_LOG"\nif [ "$1" = show ]; then echo loaded; fi\n'
                             'case "$1" in stop) touch "$FIXTURE_LOG.stopped";; start) rm -f "$FIXTURE_LOG.stopped";; '
                             'is-active) test ! -f "$FIXTURE_LOG.stopped";; esac\n')
        systemctl.chmod(0o755)
        self.env = {"PATH": str(self.work) + os.pathsep + os.environ["PATH"], "FIXTURE_LOG": str(self.log),
                    "FIXTURE_BUILD": self.build}
        self.success = {"status": "success"}

    def test_postinstall_records_only_started_build_and_retains_pending_on_failure(self):
        updater_dir = self.root / "bin/node-updater"
        updater_dir.mkdir(parents=True)
        (updater_dir / "release.json").write_text(json.dumps({"target_build": self.build}))
        updater = updater_dir / "node_updater"
        updater.write_text('#!/bin/sh\necho "$*" >> "$FIXTURE_LOG"\nexit "$RECORD_EXIT"\n')
        updater.chmod(0o755)
        for package in ["deb", "rpm"]:
            hook = (PUBLISH / (package + "_pkg") / "buckyos_postinstall").read_text()
            hook = hook.replace("/opt/buckyos", str(self.root)).replace("/etc/systemd/system", str(self.work))
            for code in [1, 0]:
                with self.subTest(package=package, code=code):
                    self.log.write_text("")
                    self.pending.touch()
                    result = subprocess.run(
                        ["bash", "-ec", hook], env={**os.environ, **self.env, "RECORD_EXIT": str(code)},
                        capture_output=True, text=True,
                    )
                    self.assertEqual(result.returncode, code, result.stderr)
                    calls = self.log.read_text().splitlines()
                    self.assertLess(calls.index("is-active --quiet buckyos.service"), calls.index(
                        f"record-install --root {self.root} --target-build {self.build}"))
                    self.assertEqual(self.pending.exists(), code != 0)

    def run_hook(self, preflight, migrate):
        reports = json.dumps({"preflight": preflight, "migrate": migrate})
        with patch.dict(os.environ, {**self.env, "FIXTURE_REPORTS": reports}), patch.object(self.hook, "writers", return_value=[]):
            self.hook.prepare(self.root, self.build, "lite", self.work, self.work / "units", "deb")

    def test_conflict_before_stop(self):
        with self.assertRaisesRegex(RuntimeError, "preflight"):
            self.run_hook({"status": "unsupported_schema", "recovery": "unchanged", "code": 2}, self.success)
        self.assertEqual(self.log.read_text().splitlines(), ["preflight"])
        self.assertFalse(self.pending.exists())

    def test_readable_prepare_failure_restarts_old_node(self):
        with self.assertRaisesRegex(RuntimeError, "unchanged"):
            self.run_hook(self.success, {"status": "migration_failed", "recovery": "unchanged", "code": 1})
        lines = self.log.read_text().splitlines()
        self.assertLess(lines.index("stop buckyos.service"), lines.index("migrate"))
        self.assertEqual(lines[-1], "start buckyos.service")
        self.assertFalse(self.pending.exists())
        self.assertFalse(self.hold.exists())
        self.assertEqual((self.root / "retained").read_text(), "original")

    def test_missing_result_keeps_stop_guard_and_pins_retry(self):
        with self.assertRaises(FileNotFoundError):
            self.run_hook(self.success, {"write": False, "code": 2})
        self.assertTrue(self.hold.is_file())
        self.assertEqual(json.loads(self.pending.read_bytes())["target_build"], self.build)
        self.assertNotIn("start buckyos.service", self.log.read_text())
        self.log.write_text("")
        self.run_hook({"code": 9}, self.success)
        self.assertNotIn("preflight", self.log.read_text())
        self.assertIn("migrate", self.log.read_text())
        self.assertTrue(self.hold.is_file())

    def test_forged_success_recovery_cannot_authorize_copy(self):
        with self.assertRaisesRegex(RuntimeError, "incomplete"):
            self.run_hook(self.success, {"status": "migration_failed", "recovery": "success", "code": 1})
        self.assertTrue(self.hold.exists())
