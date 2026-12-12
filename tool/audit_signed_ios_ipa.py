#!/usr/bin/env python3
"""Verify a signed IPA and emit non-sensitive release evidence."""
import argparse
import datetime
import fnmatch
import hashlib
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile


def command(*args, cwd=None):
    return subprocess.run(args, cwd=cwd, check=True, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE).stdout


def sha256_file(path):
    digest = hashlib.sha256()
    with path.open('rb') as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def entitlement_matches(value, allowed):
    if isinstance(value, str) and isinstance(allowed, str):
        return fnmatch.fnmatchcase(value, allowed)
    if isinstance(value, list) and isinstance(allowed, list):
        return all(any(entitlement_matches(item, candidate) for candidate in allowed)
                   for item in value)
    return value == allowed


def verify_version(info, pubspec):
    matches = re.findall(r'^version:\s*([0-9]+(?:\.[0-9]+){2})\+([0-9]+)\s*(?:#.*)?$',
                         pubspec, re.MULTILINE)
    if len(matches) != 1:
        raise ValueError('Expected one release version+build in pubspec.yaml')
    actual = (str(info['CFBundleShortVersionString']), str(info['CFBundleVersion']))
    expected = matches[0]
    if actual != expected:
        raise ValueError(f'IPA version/build {actual[0]} ({actual[1]}) does not match '
                         f'pubspec.yaml {expected[0]} ({expected[1]})')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('ipa', type=Path)
    parser.add_argument('--pubspec', required=True, type=Path)
    parser.add_argument('--scratch', required=True, type=Path)
    parser.add_argument('--summary', required=True, type=Path)
    args = parser.parse_args()
    ipa = args.ipa.resolve(strict=True)
    digest = sha256_file(ipa)
    with tempfile.TemporaryDirectory(prefix='ipa-audit-', dir=args.scratch) as tmp:
        root = Path(tmp)
        command('ditto', '-x', '-k', str(ipa), str(root))
        apps = list((root / 'Payload').glob('*.app'))
        if len(apps) != 1:
            raise ValueError('IPA must contain exactly one application')
        app = apps[0]
        info = plistlib.loads((app / 'Info.plist').read_bytes())
        verify_version(info, args.pubspec.read_text())
        bundle = info['CFBundleIdentifier']
        version = info['CFBundleShortVersionString']
        build = info['CFBundleVersion']
        if bundle != 'org.freevia.backgammonbuddy':
            raise ValueError('Unexpected bundle identifier')
        command('codesign', '--verify', '--deep', '--strict', '--verbose=2', str(app))
        entitlements = plistlib.loads(command('codesign', '-d', '--entitlements', ':-', str(app)))
        profile = plistlib.loads(command('security', 'cms', '-D', '-i', str(app / 'embedded.mobileprovision')))
        permitted = profile['Entitlements']
        application_id = entitlements['application-identifier']
        if not fnmatch.fnmatchcase(application_id, permitted['application-identifier']):
            raise ValueError('Signed application identifier does not match provisioning profile')
        teams = profile['TeamIdentifier']
        if entitlements.get('com.apple.developer.team-identifier') not in teams:
            raise ValueError('Signed team does not match provisioning profile')
        if not application_id.endswith('.' + bundle):
            raise ValueError('Signed application identifier does not match bundle identifier')
        for key, value in entitlements.items():
            if key not in permitted or not entitlement_matches(value, permitted[key]):
                raise ValueError(f'Signed entitlement does not match provisioning profile: {key}')
        if entitlements.get('get-task-allow', False) or permitted.get('get-task-allow', False):
            raise ValueError('App Store export must not allow debugging')
        if profile.get('ProvisionedDevices') or profile.get('ProvisionsAllDevices'):
            raise ValueError('Expected an App Store provisioning profile')
        expiry = profile['ExpirationDate'].replace(tzinfo=datetime.timezone.utc)
        if expiry <= datetime.datetime.now(datetime.timezone.utc):
            raise ValueError('Provisioning profile has expired')
        command('codesign', '-d', '--extract-certificates', str(app), cwd=root)
        cert = (root / 'codesign0').read_bytes()
        if cert not in profile['DeveloperCertificates']:
            raise ValueError('Signing certificate does not match provisioning profile')
        lines = [
            '### Signed iOS IPA audit',
            f'- SHA-256: `{digest}`',
            f'- Bundle: `{bundle}`',
            f'- Version / build: `{version}` / `{build}`',
            f'- SDK: `{info.get("DTSDKName", "unknown")}` (build `{info.get("DTSDKBuild", "unknown")}`)',
            '- Code signature: verified (deep, strict)',
            '- Provisioning: signed entitlements, team, distribution profile and signing certificate match; debugging disabled',
            f'- Provisioning profile expiry (UTC): {expiry.isoformat()}',
        ]
        report = '\n'.join(lines) + '\n'
        print(report, end='')
        with args.summary.open('a') as summary:
            summary.write(report)


if __name__ == '__main__':
    main()
