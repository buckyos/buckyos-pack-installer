from __future__ import annotations

import unittest
from pathlib import Path

import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import make_local_osx_pkg


class MakeLocalOsxPkgTests(unittest.TestCase):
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
