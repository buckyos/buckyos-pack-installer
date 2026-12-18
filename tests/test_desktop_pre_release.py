"""Exercise refusal of legacy desktop installations without touching host services."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class DesktopPreReleaseTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which('zsh'), 'zsh required')
    def test_pkg_refuses_old_daemon_and_plists_before_mode_selection(self):
        template = (ROOT/'macos_pkg/scripts/buckyos_preinstall').read_text()
        for legacy in ('service/bin/node-daemon/node_daemon',
                       'Library/LaunchDaemons/buckyos.service.plist',
                       'Library/LaunchAgents/buckyos.service.plist'):
            with self.subTest(legacy=legacy), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                old = root/legacy
                old.parent.mkdir(parents=True)
                old.write_text('keep')
                script = root/'preinstall'
                script.write_text(template.replace('/Library/', str(root) + '/Library/'))
                (root/'desktop_mode.zsh').write_text('desktop_select_mode() { return 99; }\n')
                env = dict(os.environ, BUCKYOS_ROOT=str(root/'service'), BUCKYOS_PKG_LOCKED='1',
                           BUCKYOS_INSTALL_SILENT='1', BUCKYOS_ONLINE_INSTALL='0', BUCKYOS_SELECTED_EDITION='')
                result = subprocess.run(['zsh', str(script)], env=env, capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn('Found ' + str(old) + '. Incompatible data', result.stderr)
                self.assertEqual(old.read_text(), 'keep')
                self.assertFalse((root/'service.offline-pending').exists())

    @unittest.skipUnless(shutil.which('pwsh'), 'pwsh required')
    def test_nsis_refuses_legacy_service_before_preparing_migration(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            script = root/'check.ps1'
            script.write_text('''param($Updater, $Target)
function Get-CimInstance {
    param($ClassName, $Filter)
    if ($ClassName -ne 'Win32_Service' -or $Filter -ne "Name='buckyos'") { throw 'Unexpected query' }
    return @{ Name = 'buckyos' }
}
& $Updater -Root $Target -Build test -Silent
exit $LASTEXITCODE
''')
            result = subprocess.run(['pwsh', '-NoProfile', '-File', str(script),
                                     str(ROOT/'win_pkg/scripts/offline_update.ps1'), str(root/'service')],
                                    capture_output=True, text=True, timeout=15)
            self.assertEqual(result.returncode, 51, result.stderr)
            self.assertIn('pre-release Windows service', result.stderr)
            self.assertFalse((root/'service.offline-pending').exists())
