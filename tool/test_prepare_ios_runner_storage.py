import os
import tempfile
import unittest
from pathlib import Path

from prepare_ios_runner_storage import cleanup, prepare


class RunnerStorageTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.workspace = self.root / 'workspace'
        self.mount = self.root / 'volume'
        (self.workspace / 'app').mkdir(parents=True)
        (self.workspace / 'native/gnubg').mkdir(parents=True)
        self.mount.mkdir()

    def test_scratch_is_private_under_tmp_and_cleanup_removes_all_job_outputs(self):
        result = prepare(self.workspace, self.mount, require_mounted=False, minimum_free=0)
        build_temp = Path(result['BGB_BUILD_TEMP'])
        run = build_temp.parent
        self.assertEqual(run.parent, self.mount / 'Tmp')
        if os.name != 'nt':
            self.assertEqual(run.stat().st_mode & 0o777, 0o700)
        self.assertEqual((self.workspace / 'app/build').resolve(), run / 'app-build')
        self.assertEqual((self.workspace / 'native/gnubg/build').resolve(), run / 'gnubg-build')
        (run / 'cargo/object').write_text('build output')
        (run / 'pub/package').write_text('download')
        protected = self.root / 'shared-engine-cache'
        protected.mkdir()
        (protected / 'keep').write_text('keep')
        (run / 'temp/cache-link').symlink_to(protected, target_is_directory=True)
        (run / 'pub').chmod(0o500)
        with self.assertRaises(ValueError):
            prepare(self.workspace, self.mount, require_mounted=False, minimum_free=0)
        cleanup(self.workspace, self.mount, build_temp, require_mounted=False)
        self.assertFalse(run.exists())
        self.assertFalse((self.workspace / 'app/build').is_symlink())
        self.assertFalse((self.workspace / 'native/gnubg/build').is_symlink())
        self.assertEqual((protected / 'keep').read_text(), 'keep')

    def test_cleanup_refuses_unrecognized_storage_and_other_jobs_links(self):
        result = prepare(self.workspace, self.mount, require_mounted=False, minimum_free=0)
        build_temp = Path(result['BGB_BUILD_TEMP'])
        other = self.mount / 'Tmp' / 'another-project'
        other.mkdir()
        with self.assertRaises(ValueError):
            cleanup(self.workspace, self.mount, other / 'temp', require_mounted=False)
        link = self.workspace / 'app/build'
        link.unlink()
        link.symlink_to(other, target_is_directory=True)
        with self.assertRaises(ValueError):
            cleanup(self.workspace, self.mount, build_temp, require_mounted=False)
        self.assertTrue(other.is_dir())
        self.assertTrue(build_temp.is_dir())
        link.unlink()
        link.symlink_to(build_temp.parent / 'app-build', target_is_directory=True)
        cleanup(self.workspace, self.mount, build_temp, require_mounted=False)

    def test_cleanup_accepts_equivalent_relative_symlink_target(self):
        result = prepare(self.workspace, self.mount, require_mounted=False, minimum_free=0)
        build_temp = Path(result['BGB_BUILD_TEMP'])
        link = self.workspace / 'app/build'
        target = build_temp.parent / 'app-build'
        link.unlink()
        link.symlink_to(os.path.relpath(target, link.parent), target_is_directory=True)
        cleanup(self.workspace, self.mount, build_temp, require_mounted=False)
        self.assertFalse(build_temp.exists())

    def test_prepare_preserves_existing_shared_and_prior_directories(self):
        prior = self.mount / 'backgammon-buddy-ios-old'
        prior.mkdir()
        shared = self.mount / 'Tmp' / 'shared-cache'
        shared.mkdir(parents=True)
        result = prepare(self.workspace, self.mount, require_mounted=False, minimum_free=0)
        cleanup(self.workspace, self.mount, Path(result['BGB_BUILD_TEMP']), require_mounted=False)
        self.assertTrue(prior.is_dir())
        self.assertTrue(shared.is_dir())

    def test_rejects_nonmount_and_symlinked_scratch(self):
        with self.assertRaises(ValueError):
            prepare(self.workspace, self.mount, require_mounted=True, minimum_free=0)
        link = self.mount / 'Tmp'
        link.symlink_to(self.root, target_is_directory=True)
        with self.assertRaises(ValueError):
            prepare(self.workspace, self.mount, require_mounted=False, minimum_free=0)
        with self.assertRaises(ValueError):
            prepare(self.workspace, self.root, require_mounted=False, minimum_free=10**30)


if __name__ == '__main__':
    unittest.main()
