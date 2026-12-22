import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import package_common as common


class DesktopProfileStagingTests(unittest.TestCase):
    def test_each_package_pins_its_own_release_profile(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            folder = root/'source/etc/product-profiles'
            folder.mkdir(parents=True)
            for edition in ('full', 'lite'):
                (folder/(edition+'.json')).write_text(json.dumps({'schema_version': 1, 'edition': edition,
                    'capabilities': {'container': edition == 'full'}, 'preinstalled_script_apps': [{'version': 'release-owned'}]}))
            (folder.parent/'product.json').write_text(json.dumps({'edition': 'full'}))
            for edition in ('full', 'lite'):
                destination = root/edition
                if edition == 'full':
                    with self.assertRaisesRegex(ValueError, 'requires PAIOS'):
                        common.stage_desktop_profiles(root/'source', destination, edition)
                    (destination/'bin/paios-images').mkdir(parents=True)
                    (destination/'bin/paios-images/paios_images.json').touch()
                common.stage_desktop_profiles(root/'source', destination, edition)
                self.assertEqual((destination/'etc/product.json').read_bytes(), (folder/(edition+'.json')).read_bytes())
                self.assertFalse((destination/'etc/product-profiles').exists())
            self.assertEqual(common.staged_product_edition(root/'source'), 'full')
            (root/'lite/bin/paios-images').mkdir(parents=True)
            with self.assertRaisesRegex(ValueError, 'must not carry'):
                common.stage_desktop_profiles(root/'source', root/'lite', 'lite')
            (folder/'lite.json').unlink()
            with self.assertRaises(FileNotFoundError):
                common.stage_desktop_profiles(root/'source', root/'missing', 'lite')
