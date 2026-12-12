import hashlib
from pathlib import Path
import tempfile
import unittest
from audit_signed_ios_ipa import entitlement_matches, sha256_file, verify_version


class EntitlementMatchTest(unittest.TestCase):
    def test_sha256_streams_empty_and_multichunk_files(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'payload'
            for data in (b'', b'a' * (1024 * 1024 + 17)):
                path.write_bytes(data)
                self.assertEqual(sha256_file(path), hashlib.sha256(data).hexdigest())

    def test_release_version_matches_pubspec(self):
        info = {'CFBundleShortVersionString': '0.16.7', 'CFBundleVersion': '36'}
        verify_version(info, 'name: app\nversion: 0.16.7+36\n')
        for bad, expected in (('version: 0.16.7+35\n', '0.16.7 (35)'),
                              ('version: 0.16.6+36\n', '0.16.6 (36)')):
            with self.assertRaises(ValueError) as error:
                verify_version(info, bad)
            self.assertIn('0.16.7 (36)', str(error.exception))
            self.assertIn(expected, str(error.exception))

    def test_exact_and_wildcard(self):
        self.assertTrue(entitlement_matches('TEAM.bundle', 'TEAM.*'))
        self.assertFalse(entitlement_matches('OTHER.bundle', 'TEAM.*'))
        self.assertTrue(entitlement_matches(['TEAM.bundle'], ['TEAM.*']))
        self.assertFalse(entitlement_matches(['TEAM.bundle', 'OTHER.bundle'], ['TEAM.*']))
        self.assertTrue(entitlement_matches(False, False))
        self.assertFalse(entitlement_matches(True, False))


if __name__ == '__main__':
    unittest.main()
