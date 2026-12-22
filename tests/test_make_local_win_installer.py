import shutil
import tempfile
import unittest
from pathlib import Path

import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import make_local_win_installer as winpkg  # noqa: E402


class WindowsPackagerTests(unittest.TestCase):
    def test_reinstall_restores_each_component_directory_before_using_defaults(self) -> None:
        for architecture in ("amd64", "arm64"):
            with self.subTest(architecture=architecture), tempfile.TemporaryDirectory() as td:
                root = Path(td)
                components = [
                    winpkg.PublishComponent(
                        key="buckyos", name="BuckyOS Service", kind="app",
                        optional=True, default_selected=True, src=None,
                        default_target="C:\\BuckyOS", system_service=True,
                    ),
                    winpkg.PublishComponent(
                        key="BuckyOSApp", name="BuckyOS App", kind="bundle",
                        optional=True, default_selected=True, src="buckyosapp.exe",
                        default_target="C:\\BuckyOS\\BuckyOSApp", system_service=False,
                    ),
                ]
                for comp in components:
                    (root / "payload" / comp.key).mkdir(parents=True)
                out_path = root / "installer.nsi"
                winpkg.generate_nsis_script(
                    title="BuckyOS", version="0.7.0+test", architecture=architecture,
                    components=components, payload_dir=root / "payload", out_path=out_path,
                )
                script = out_path.read_text(encoding="utf-8-sig")
                init = script.split("Function .onInit\n", 1)[1].split("FunctionEnd", 1)[0]
                for comp in components:
                    var = f"$InstDir_{comp.key.lower()}"
                    # Read the exact per-component key written by the previous installer.
                    registry_key = f'HKCU "Software\\BuckyOS" "InstDir_{comp.key}"'
                    self.assertIn(f'WriteRegStr {registry_key} "{var}"', script)
                    self.assertIn(f"ReadRegStr {var} {registry_key}", init)
                    default = winpkg._escape_nsis_string(winpkg._nsis_default_target(comp))
                    self.assertIn(
                        f'  ${{If}} {var} == ""\n'
                        f'    StrCpy {var} "{default}"\n'
                        '  ${EndIf}',
                        init,
                    )
                    self.assertIn(f'78% 12u "{var}"', script)
                self.assertIn(
                    '  ${If} $InstDir_buckyos == ""\n'
                    '    Call FindExistingBuckyOSRoot\n'
                    '    StrCpy $InstDir_buckyos $ExistingBuckyRoot\n'
                    '  ${EndIf}',
                    init,
                )
                self.assertEqual(init.count("Call FindExistingBuckyOSRoot"), 1)
                self.assertNotIn("Call StopExistingBuckyOS", init)
                if architecture == "amd64":
                    self.assertLess(init.index("SetRegView 64"), init.index("ReadRegStr"))
                discovery = script.split("Function FindExistingBuckyOSRoot\n", 1)[1].split("FunctionEnd", 1)[0]
                self.assertIn('HKCU "Environment" "BUCKYOS_ROOT"', discovery)
                self.assertNotIn("HKLM", discovery)
                self.assertNotIn("sc stop buckyos", script)
                self.assertNotIn("nsExec::", discovery)

    def test_windows_cmd_fallback_keeps_cmd_filename(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            src = root / "src"
            dst = root / "dst"
            src.mkdir()
            (src / "buckyos.cmd").write_bytes(b"@echo off")

            layout = winpkg.AppLayout(
                source_rootfs=src,
                target_rootfs=Path("C:/BuckyOS"),
                module_paths=["buckyos"],
                data_paths=[],
                clean_paths=[],
                module_source_paths={"buckyos": str(src / "buckyos")},
                data_source_paths={},
            )

            winpkg._stage_buckyos_app_root(src_root=src, dst_root=dst, layout=layout)

            self.assertTrue((dst / "buckyos.cmd").is_file())
            self.assertFalse((dst / "buckyos").exists())

    def test_windows_exe_fallback_keeps_exe_filename(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            src = root / "src"
            dst = root / "dst"
            src.mkdir()
            (src / "tool.exe").write_bytes(b"fake exe")

            layout = winpkg.AppLayout(
                source_rootfs=src,
                target_rootfs=Path("C:/BuckyOS/tool"),
                module_paths=["tool"],
                data_paths=[],
                clean_paths=[],
                module_source_paths={"tool": str(src / "tool")},
                data_source_paths={},
            )

            winpkg._stage_buckyos_app_root(src_root=src, dst_root=dst, layout=layout)

            self.assertTrue((dst / "tool.exe").is_file())
            self.assertFalse((dst / "tool").exists())

    def test_a_single_program_bundle_keeps_its_own_notices(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            staged, payload = Path(td) / "BuckyOSApp", Path(td) / "payload"
            (staged / "licenses/buckyosapp").mkdir(parents=True)
            payload.mkdir()
            for name in ("buckyosapp.exe", ".install-buckyosapp.json", "licenses/buckyosapp/LICENSE", "licenses/buckyosapp/NOTICE"):
                (staged / name).write_text(name, encoding="utf-8")

            winpkg._stage_bundle(staged / "buckyosapp.exe", payload)
            files = sorted(path.relative_to(payload).as_posix() for path in payload.rglob("*") if path.is_file())
            self.assertEqual(files, ["buckyosapp.exe", "licenses/buckyosapp/LICENSE", "licenses/buckyosapp/NOTICE"])

            shutil.rmtree(staged / "licenses")
            shutil.rmtree(payload)
            payload.mkdir()
            winpkg._stage_bundle(staged / "buckyosapp.exe", payload)
            self.assertEqual([path.name for path in payload.iterdir()], ["buckyosapp.exe"])

    def test_buckyosapp_is_stopped_before_install_reinstall_and_uninstall(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            payload = root / "payload"
            app_payload = payload / "BuckyOSApp"
            app_payload.mkdir(parents=True)
            (app_payload / "buckyosapp.exe").write_bytes(b"fake exe")
            out_path = root / "installer.nsi"

            winpkg.generate_nsis_script(
                title="BuckyOS",
                version="0.7.0+test",
                architecture="amd64",
                components=[
                    winpkg.PublishComponent(
                        key="BuckyOSApp",
                        name="BuckyOS App",
                        kind="bundle",
                        optional=True,
                        default_selected=True,
                        src="buckyosapp.exe",
                        default_target="C:\\BuckyOS\\BuckyOSApp",
                        system_service=False,
                    )
                ],
                payload_dir=payload,
                out_path=out_path,
            )

            script = out_path.read_text(encoding="utf-8-sig")
            self.assertIn("Function StopBuckyOSApp", script)
            self.assertIn("Function un.StopBuckyOSApp", script)
            self.assertEqual(script.count("taskkill /F /T /IM buckyosapp.exe >nul 2>&1"), 2)

            install_section = script.index('Section "BuckyOS App" SEC_BUCKYOSAPP')
            install_stop = script.index("Call StopBuckyOSApp", install_section)
            install_extract = script.index("File /r", install_stop)
            self.assertLess(install_stop, install_extract)

            uninstall_section = script.index("Section Uninstall")
            uninstall_stop = script.index("Call un.StopBuckyOSApp", uninstall_section)
            uninstall_remove = script.index('RMDir /r "$InstDir_buckyosapp"', uninstall_stop)
            self.assertLess(uninstall_stop, uninstall_remove)

    def test_buckyos_task_lifecycle_uses_component_hooks(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            payload = root / "payload"
            component_payload = payload / "buckyos"
            hooks_dir = component_payload / "scripts" / "hooks"
            hooks_dir.mkdir(parents=True)
            (hooks_dir / "postinstall.ps1").write_text("exit 0\n", encoding="utf-8")
            (hooks_dir / "preuninstall.ps1").write_text("exit 0\n", encoding="utf-8")

            out_path = root / "installer.nsi"
            winpkg.generate_nsis_script(
                title="BuckyOS",
                version="0.6.0+test",
                architecture="amd64",
                components=[
                    winpkg.PublishComponent(
                        key="buckyos",
                        name="BuckyOS Service",
                        kind="app",
                        optional=True,
                        default_selected=True,
                        src=None,
                        default_target="C:\\BuckyOS\\",
                        system_service=True,
                    )
                ],
                payload_dir=payload,
                out_path=out_path,
            )

            script = out_path.read_text(encoding="utf-8-sig")
            self.assertIn("; Run buckyos postinstall hook", script)
            self.assertIn("; Run buckyos preuninstall hook", script)
            self.assertLess(script.index("File /r"), script.index('RMDir /r "$InstDir_buckyos\\bin\\smb-service"'))
            self.assertNotIn('schtasks /Create /TN "BuckyOSNodeDaemonKeepAlive"', script)
            self.assertNotIn('WriteRegStr HKCU "Software\\Microsoft\\Windows\\CurrentVersion\\Run" "BuckyOSDaemon"', script)

    def test_service_prerequisites_are_silent_and_non_listening(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            payload = root / "payload"
            service_bin = payload / "buckyos" / "bin"
            service_bin.mkdir(parents=True)
            (service_bin / "stop.ps1").write_text("exit 0\n", encoding="utf-8")
            bundled_vcredist = root / "vcredist_x64.exe"
            bundled_vcredist.write_bytes(b"fake vcredist")
            out_path = root / "installer.nsi"

            winpkg.generate_nsis_script(
                title="BuckyOS",
                version="0.7.0+test",
                architecture="amd64",
                components=[
                    winpkg.PublishComponent(
                        key="buckyos",
                        name="BuckyOS Service",
                        kind="app",
                        optional=True,
                        default_selected=True,
                        src=None,
                        default_target="C:\\BuckyOS\\",
                        system_service=True,
                    )
                ],
                payload_dir=payload,
                out_path=out_path,
                bundled_vcredist=bundled_vcredist,
            )

            script = out_path.read_text(encoding="utf-8-sig")
            self.assertIn("SetCompressor lzma", script)
            self.assertNotIn("SetCompressor /SOLID", script)
            self.assertIn('/install /quiet /norestart', script)
            self.assertIn('StrCmp $VCRedistInstallCode 1641 vcredist_install_reboot', script)
            self.assertIn('StrCmp $VCRedistInstallCode 3010 vcredist_install_reboot', script)
            self.assertIn('Call InstallBundledVCRedist', script)
            self.assertNotIn('Install or repair it now?', script)
            self.assertNotIn('Please re-run setup.', script)
            self.assertIn("File /oname=node_updater.exe", script)
            complete = script.split('Section "-PostInstall"', 1)[1].split('SectionEnd', 1)[0]
            self.assertIn('${SectionIsSelected} ${SEC_BUCKYOS}', complete)
            self.assertIn('record-install --root "$InstDir_buckyos" --target-build "${PRODUCT_VERSION}"', complete)
            self.assertLess(complete.index("record-install --root"), complete.index('Delete "$InstDir_buckyos.offline-pending"'))
            self.assertIn("Abort", complete[complete.index("record-install --root"):complete.index('Delete "$InstDir_buckyos.offline-pending"')])
            self.assertIn('offline_update.ps1" -Root', script)
            self.assertIn("kernel32::GetFullPathNameW", script)
            self.assertIn('-InstallerLog "$InstallerLogPath"', script)
            self.assertLess(script.index('offline_update.ps1" -Root'), script.index('File /r '))
            helper = (winpkg.WIN_PKG_PROJECT_DIR / "scripts/offline_update.ps1").read_text()
            self.assertLess(helper.index("Invoke-Updater 'preflight'"), helper.index("Suspend-NodeStartup $startup"))
            self.assertLess(helper.index("Suspend-NodeStartup $startup"), helper.index("Invoke-Updater 'migrate'"))
            self.assertIn("GetActiveTcpListeners()", script)
            self.assertNotIn("TcpListener]::new", script)
            self.assertNotIn("IPAddress]::Any", script)

    def test_lite_payload_installs_without_docker(self) -> None:
        """BuckyOS Desktop Lite (etc/product.json) never requires Docker; the
        full edition still checks it."""
        lite = {"edition": "lite", "capabilities": {"container": False}}
        for profile, expect_docker, expect_name in (
            (None, True, "buckyos-standard-windows-amd64-0.7.0+test.exe"),
            (lite, False, "buckyos-lite-windows-amd64-0.7.0+test.exe"),
        ):
            with tempfile.TemporaryDirectory() as td:
                root = Path(td)
                payload = root / "payload"
                (payload / "buckyos" / "etc").mkdir(parents=True)
                if profile is not None:
                    import json
                    (payload / "buckyos" / "etc" / "product.json").write_text(json.dumps(profile), encoding="utf-8")
                out_path = root / "installer.nsi"
                winpkg.generate_nsis_script(
                    title="BuckyOS",
                    version="0.7.0+test",
                    architecture="amd64",
                    components=[
                        winpkg.PublishComponent(
                            key="buckyos",
                            name="BuckyOS Service",
                            kind="app",
                            optional=True,
                            default_selected=True,
                            src=None,
                            default_target="C:\\BuckyOS\\",
                            system_service=True,
                        )
                    ],
                    payload_dir=payload,
                    out_path=out_path,
                )
                script = out_path.read_text(encoding="utf-8-sig")
                self.assertIn("offline_mode.ps1", script)
                self.assertIn("-Action Select", script)
                self.assertNotIn("/LITE", script)
                self.assertNotIn("MUI_PAGE_COMPONENTS", script)
                self.assertIn("File /oname=product.json", script)
                self.assertNotIn("Function CheckDockerDesktopForUser", script)
                self.assertIn("-Action Apply", script)
                self.assertIn(f'OutFile "{expect_name}"', script)
                self.assertIn("Call IsVCRedistInstalled", script)

    def test_buckyos_postinstall_does_not_delete_missing_task(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            payload = Path(td) / "buckyos"

            winpkg._stage_windows_hooks("buckyos", payload)

            hook = payload / "scripts" / "hooks" / "postinstall.ps1"
            text = hook.read_text(encoding="utf-8")

            self.assertNotIn("schtasks.exe /Delete", text)
            self.assertIn("Register-ScheduledTask -TaskName $TaskName", text)
            self.assertIn("New-ScheduledTaskAction -Execute 'wscript.exe' -Argument $LoaderArguments", text)
            self.assertIn("'ServiceAccount' } else { 'Interactive'", text)

    def test_node_daemon_loader_vbs_no_longer_wraps_powershell(self) -> None:
        loader = Path(winpkg.__file__).resolve().parent / "win_pkg" / "scripts" / "node_daemon_loader.vbs"

        text = loader.read_text(encoding="utf-8")

        self.assertNotIn("powershell.exe", text.lower())
        self.assertIn("shell.CurrentDirectory", text)
        self.assertIn("Win32_Process", text)
        self.assertIn("--enable_active", text)

    def test_service_script_copy_excludes_hook_sources(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            dst = Path(td) / "scripts"

            winpkg._copy_windows_service_scripts(Path(winpkg.__file__).resolve().parent / "win_pkg" / "scripts", dst)

            self.assertTrue((dst / "node_daemon_loader.vbs").is_file())
            self.assertFalse((dst / "node_daemon_loader.ps1").exists())
            self.assertFalse((dst / "buckyos_postinstall.ps1").exists())

    def test_firewall_rules_cover_the_script_app_deno(self) -> None:
        deno = '$DenoPath = Join-Path $Root "libexec\\buckyos-tool\\runtime\\deno.exe"'
        for name, text in (
            ("setup", winpkg._render_firewall_setup_script()),
            ("cleanup", winpkg._render_uninstall_cleanup_script([], [])),
        ):
            with self.subTest(script=name):
                self.assertIn(deno, text)
                self.assertIn("$programs += Get-Item -LiteralPath $DenoPath", text)
                self.assertIn('$RulePrefix = "BuckyOS Service"', text)
        self.assertIn('-Group "BuckyOS"', winpkg._render_firewall_setup_script())


if __name__ == "__main__":
    unittest.main()
