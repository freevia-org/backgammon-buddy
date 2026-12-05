import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest

from verify_ios_deriveddata import cache_paths_valid


class DerivedDataTest(unittest.TestCase):
    def test_project_and_workspace_without_scheme_fail_closed(self):
        env = os.environ.copy()
        env['BGB_BUILD_TEMP'] = '/Volumes/MacMini Work/Tmp'
        wrapper = Path(__file__).with_name('ios_xcrun_wrapper.sh')
        for option in ('-project', '-workspace'):
            result = subprocess.run(['bash', str(wrapper), 'xcodebuild', option, 'Probe', 'build'],
                                    env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('lacks a scheme', result.stderr)

    def test_stat_cache_paths_must_be_within_canonical_directory(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            expected = root / 'Derived' / 'SDKStatCaches.noindex'
            expected.mkdir(parents=True)
            valid = expected / 'ios.sdkstatcache'
            sibling = root / 'Derived-evil' / 'SDKStatCaches.noindex' / 'ios.sdkstatcache'
            outside = root / 'elsewhere'
            outside.mkdir()
            link = expected / 'escape'
            link.symlink_to(outside, target_is_directory=True)
            line = lambda path: 'clang-stat-cache -o ' + shlex.quote(str(path))
            self.assertTrue(cache_paths_valid([line(valid)], expected))
            self.assertFalse(cache_paths_valid([line(sibling)], expected))
            self.assertFalse(cache_paths_valid([line(link / 'ios.sdkstatcache')], expected))
            self.assertFalse(cache_paths_valid([], expected))


if __name__ == '__main__':
    unittest.main()
