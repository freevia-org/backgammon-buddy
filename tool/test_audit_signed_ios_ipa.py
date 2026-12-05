import unittest
from audit_signed_ios_ipa import entitlement_matches, verify_version


class EntitlementMatchTest(unittest.TestCase):
    def test_release_version_matches_pubspec(self):
        info = {'CFBundleShortVersionString': '0.16.7', 'CFBundleVersion': '36'}
        verify_version(info, 'name: app\nversion: 0.16.7+36\n')
        for bad in ('version: 0.16.7+35\n', 'version: 0.16.6+36\n'):
            with self.assertRaises(ValueError):
                verify_version(info, bad)

    def test_exact_and_wildcard(self):
        self.assertTrue(entitlement_matches('TEAM.bundle', 'TEAM.*'))
        self.assertFalse(entitlement_matches('OTHER.bundle', 'TEAM.*'))
        self.assertTrue(entitlement_matches(['TEAM.bundle'], ['TEAM.*']))
        self.assertFalse(entitlement_matches(['TEAM.bundle', 'OTHER.bundle'], ['TEAM.*']))
        self.assertTrue(entitlement_matches(False, False))
        self.assertFalse(entitlement_matches(True, False))


if __name__ == '__main__':
    unittest.main()
