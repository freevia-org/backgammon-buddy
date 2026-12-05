import hashlib
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

TOOL_DIR = Path(__file__).resolve().parent
REPO = TOOL_DIR.parent


class EngineCacheTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.entry = self.root / 'entry'
        self.out = self.entry / 'flutter-engine-source/engine/src/out'
        self.src = self.entry / 'flutter-engine-source/engine/src/flutter'
        self.out.mkdir(parents=True)
        self.src.mkdir(parents=True)
        (self.out / 'engine.bin').write_bytes(b'verified engine')
        (self.src / 'source.txt').write_text('after\n')
        self.patch = self.root / 'change.patch'
        self.patch.write_text('--- a/source.txt\n+++ b/source.txt\n@@ -1 +1 @@\n-before\n+after\n')
        subprocess.run(['git', 'init', '-q', str(self.src)], check=True)
        (self.entry / 'complete').touch()
        (self.entry / 'sdk-stub-overlay.json').write_text('{}')
        (self.entry / 'depot_tools_revision').write_text('pinned\n')
        digest = hashlib.sha256((self.out / 'engine.bin').read_bytes()).hexdigest()
        (self.entry / 'outputs.sha256').write_text(f'{digest}  engine.bin\n')

    def check_cache(self):
        env = os.environ.copy()
        env.update(DEPOT_TOOLS_REVISION='pinned', ENGINE_PATCH=str(self.patch))
        return subprocess.run(
            ['bash', '-c', 'source "$1"; engine_cache_try "$2"',
             'cache-test', str(TOOL_DIR / 'ios_engine_cache.sh'), str(self.entry)],
            env=env, capture_output=True, text=True,
        )

    def test_valid_entry_is_read_only_and_corrupt_entry_is_preserved(self):
        self.assertEqual(self.check_cache().returncode, 0)
        (self.out / 'engine.bin').write_bytes(b'corrupt')
        self.assertNotEqual(self.check_cache().returncode, 0)
        self.assertEqual((self.out / 'engine.bin').read_bytes(), b'corrupt')
        self.assertTrue((self.entry / 'complete').exists())

    def test_empty_manifest_or_missing_marker_is_rejected(self):
        (self.entry / 'outputs.sha256').write_text('')
        self.assertNotEqual(self.check_cache().returncode, 0)
        (self.entry / 'complete').unlink()
        self.assertNotEqual(self.check_cache().returncode, 0)
        self.assertTrue(self.entry.is_dir())

    def test_patch_and_depot_revision_must_match(self):
        (self.src / 'source.txt').write_text('before\n')
        self.assertNotEqual(self.check_cache().returncode, 0)
        (self.src / 'source.txt').write_text('after\n')
        (self.entry / 'depot_tools_revision').write_text('unexpected\n')
        self.assertNotEqual(self.check_cache().returncode, 0)
        self.assertTrue((self.entry / 'complete').exists())

    def test_cache_miss_stops_before_creating_engine_checkout(self):
        scripts = self.root / 'bin'
        scripts.mkdir()
        flutter = scripts / 'flutter'
        flutter.write_text('#!/bin/sh\nprintf "{\\"frameworkRevision\\":\\"abc\\",\\"engineRevision\\":\\"def\\"}\\n"\n')
        flutter.chmod(0o755)
        git = scripts / 'git'
        git.write_text(f'#!/bin/sh\ntouch "{self.root / "git-ran"}"\nexit 1\n')
        git.chmod(0o755)
        for name, output in [('xcodebuild', 'Xcode 27.2'), ('xcrun', '27.2')]:
            binary = scripts / name
            binary.write_text(f'#!/bin/sh\nprintf "%s\\n" "{output}"\n')
            binary.chmod(0o755)
        build = self.root / 'build'
        build.mkdir()
        cache = self.root / 'empty-cache'
        cache.mkdir()
        env = os.environ.copy()
        env.update(PATH=f'{scripts}:' + env['PATH'], RUNNER_TEMP=str(build),
                   BGB_BUILD_TEMP=str(build), GITHUB_WORKSPACE=str(REPO),
                   FLUTTER_ROOT=str(self.root / 'flutter-sdk'),
                   BGB_ENGINE_CACHE_DIR=str(cache), GITHUB_REF='refs/heads/master')
        p = subprocess.run(['bash', str(TOOL_DIR / 'build_flutter_ios_engine.sh')],
                           env=env, capture_output=True, text=True, timeout=30)
        self.assertNotEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn('No source checkout was started', p.stdout + p.stderr)
        self.assertFalse((build / 'flutter-engine-source').exists())
        self.assertFalse((self.root / 'git-ran').exists())
        self.assertEqual(list(cache.iterdir()), [])


if __name__ == '__main__':
    unittest.main()
