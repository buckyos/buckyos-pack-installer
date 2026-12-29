from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import make_local_osx_pkg


class MakeLocalOsxPkgTests(unittest.TestCase):
    def test_expanded_payload_image_requirements(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            payload = Path(td) / "Payload"
            root = payload / "opt/buckyos"
            (root / "etc").mkdir(parents=True)

            def verify(edition, *, require_images=False, require_tools=False):
                standard = edition == "standard"
                (root / "etc/product.json").write_text(json.dumps({
                    "edition": "full" if standard else "lite",
                    "capabilities": {"container": standard},
                }))
                failures = []
                make_local_osx_pkg._verify_buckyos_assets(
                    payload, Path(f"buckyos-{edition}-macos-amd64-1.pkg"), failures,
                    require_paios_images=require_images, require_ext_tools=require_tools,
                )
                return failures

            self.assertEqual(verify("lite"), [])
            self.assertIn("payload has no bin/ext-tools/ext_tools.json", verify("lite", require_tools=True))
            missing = "payload has no bin/paios-images/paios_images.json"
            self.assertIn(missing, verify("standard"))
            self.assertIn(missing, verify("lite", require_images=True))

            images = root / "bin/paios-images"
            images.mkdir(parents=True)
            (images / "image.tar").touch()
            self.assertIn("Lite package must not carry PAIOS images", verify("lite"))

    def test_pkg_target_uses_publish_config(self) -> None:
        component = make_local_osx_pkg.PublishComponent(
            key="command-line-tool",
            name="Command Line Tool",
            kind="app",
            optional=True,
            default_selected=True,
            src=None,
            default_target="/usr/local/bin/",
        )

        self.assertEqual(make_local_osx_pkg._resolve_component_pkg_target(component), Path("/usr/local/bin"))

    def test_dropped_modules_are_still_removed_after_the_module_list_is_regenerated(self) -> None:
        hook = Path(make_local_osx_pkg.__file__).parent / "macos_pkg/scripts/buckyos_preinstall"
        script = make_local_osx_pkg._replace_marked_block(hook.read_text(encoding="utf-8"), "modules", [])
        self.assertNotIn("bin/node-daemon\"\n", script)
        self.assertIn('rm -rf "$BUCKYOS_ROOT/bin/smb-service"\n', script)


if __name__ == "__main__":
    unittest.main()
