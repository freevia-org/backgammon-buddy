import tempfile
from pathlib import Path
import unittest

from ios_engine_cache_cleanup import cleanup


class CacheCleanupTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name) / 'cache'
        self.entry = self.root / 'master' / ('a' * 64)
        self.entry.mkdir(parents=True)
        (self.entry / '.bootstrap-owner').write_text('123-1\n')
        (self.entry / 'source').mkdir()
        (self.entry / 'source' / 'file').write_text('x')
        self.shared = self.root / 'ref-claude' / 'other'
        self.shared.mkdir(parents=True)

    def test_removes_only_owned_incomplete_entry(self):
        cleanup(self.root, self.entry, '123-1')
        self.assertFalse(self.entry.exists())
        self.assertTrue(self.shared.is_dir())

    def test_preserves_complete_and_other_owner(self):
        (self.entry / 'complete').touch()
        cleanup(self.root, self.entry, '123-1')
        self.assertTrue(self.entry.is_dir())
        with self.assertRaises(ValueError):
            cleanup(self.root, self.entry, '124-1')
        self.assertTrue(self.entry.is_dir())

    def test_rejects_unrecognized_path_and_symlink(self):
        with self.assertRaises(ValueError):
            cleanup(self.root, self.shared, '123-1')
        link = self.root / 'master' / ('b' * 64)
        link.symlink_to(self.shared, target_is_directory=True)
        with self.assertRaises(ValueError):
            cleanup(self.root, link, '123-1')
        self.assertTrue(self.shared.is_dir())


if __name__ == '__main__':
    unittest.main()
