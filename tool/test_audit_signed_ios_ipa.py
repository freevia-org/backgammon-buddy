import unittest
from audit_signed_ios_ipa import entitlement_matches


class EntitlementMatchTest(unittest.TestCase):
    def test_exact_and_wildcard(self):
        self.assertTrue(entitlement_matches('TEAM.bundle', 'TEAM.*'))
        self.assertFalse(entitlement_matches('OTHER.bundle', 'TEAM.*'))
        self.assertTrue(entitlement_matches(['TEAM.bundle'], ['TEAM.*']))
        self.assertFalse(entitlement_matches(['TEAM.bundle', 'OTHER.bundle'], ['TEAM.*']))
        self.assertTrue(entitlement_matches(False, False))
        self.assertFalse(entitlement_matches(True, False))


if __name__ == '__main__':
    unittest.main()
