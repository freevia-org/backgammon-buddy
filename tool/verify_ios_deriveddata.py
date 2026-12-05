#!/usr/bin/env python3
"""Fail closed unless the Flutter xcrun route puts Xcode SDK caches outside home."""
import os
from pathlib import Path
import plistlib
import shutil
import shlex
import subprocess
import tempfile


def cache_paths_valid(lines, expected):
    paths = []
    try:
        for line in lines:
            paths.extend(Path(token).resolve() for token in shlex.split(line)
                         if 'SDKStatCaches.noindex' in token)
    except ValueError:
        return False
    return bool(paths) and all(path.is_relative_to(expected.resolve()) for path in paths)


def main():
    scratch = Path(os.environ['BGB_BUILD_TEMP'])
    wrapper = Path(__file__).with_name('ios_xcrun_wrapper.sh')
    with tempfile.TemporaryDirectory(prefix='deriveddata-probe-', dir=scratch) as directory:
        root = Path(directory)
        project = root / 'Probe.xcodeproj'
        (project / 'xcshareddata/xcschemes').mkdir(parents=True)
        (root / 'main.c').write_text('int main(void) { return 0; }\n')
        ids = [f'{n:024X}' for n in range(1, 13)]
        proj, group, target, pcfg, tcfg, pclist, tclist, source, phase, buildfile, product, products = ids
        objects = {
            proj: {'isa': 'PBXProject', 'buildConfigurationList': pclist, 'compatibilityVersion': 'Xcode 14.0', 'developmentRegion': 'en', 'mainGroup': group, 'productRefGroup': products, 'targets': [target]},
            group: {'isa': 'PBXGroup', 'children': [source, products], 'sourceTree': '<group>'},
            products: {'isa': 'PBXGroup', 'children': [product], 'name': 'Products', 'sourceTree': '<group>'},
            target: {'isa': 'PBXNativeTarget', 'buildConfigurationList': tclist, 'buildPhases': [phase], 'buildRules': [], 'dependencies': [], 'name': 'Probe', 'productName': 'Probe', 'productReference': product, 'productType': 'com.apple.product-type.tool'},
            source: {'isa': 'PBXFileReference', 'lastKnownFileType': 'sourcecode.c.c', 'path': 'main.c', 'sourceTree': '<group>'},
            product: {'isa': 'PBXFileReference', 'explicitFileType': 'compiled.mach-o.executable', 'path': 'Probe', 'sourceTree': 'BUILT_PRODUCTS_DIR'},
            phase: {'isa': 'PBXSourcesBuildPhase', 'buildActionMask': '2147483647', 'files': [buildfile], 'runOnlyForDeploymentPostprocessing': '0'},
            buildfile: {'isa': 'PBXBuildFile', 'fileRef': source},
            pcfg: {'isa': 'XCBuildConfiguration', 'buildSettings': {}, 'name': 'Release'},
            tcfg: {'isa': 'XCBuildConfiguration', 'buildSettings': {'PRODUCT_NAME': 'Probe', 'CODE_SIGNING_ALLOWED': 'NO'}, 'name': 'Release'},
            pclist: {'isa': 'XCConfigurationList', 'buildConfigurations': [pcfg], 'defaultConfigurationName': 'Release', 'defaultConfigurationIsVisible': '0'},
            tclist: {'isa': 'XCConfigurationList', 'buildConfigurations': [tcfg], 'defaultConfigurationName': 'Release', 'defaultConfigurationIsVisible': '0'},
        }
        (project / 'project.pbxproj').write_bytes(plistlib.dumps({'archiveVersion': '1', 'objectVersion': '56', 'objects': objects, 'rootObject': proj}))
        scheme = f'''<?xml version="1.0" encoding="UTF-8"?><Scheme version="1.7"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForRunning="YES"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="Probe" BlueprintName="Probe" ReferencedContainer="container:Probe.xcodeproj"/></BuildActionEntry></BuildActionEntries></BuildAction><LaunchAction buildConfiguration="Release"/></Scheme>'''
        (project / 'xcshareddata/xcschemes/Probe.xcscheme').write_text(scheme)
        bindir = root / 'bin'
        bindir.mkdir()
        shutil.copyfile(wrapper, bindir / 'xcrun')
        (bindir / 'xcrun').chmod(0o700)
        env = os.environ.copy()
        env.update(BGB_BUILD_TEMP=str(root), TMPDIR=str(root), PATH=str(bindir) + os.pathsep + env['PATH'])
        cmd = ['/usr/bin/arch', '-arm64e', 'xcrun', 'xcodebuild', '-project', str(project), '-scheme', 'Probe', '-sdk', 'iphoneos', '-resultBundlePath', str(root / 'result.xcresult'), 'build']
        result = subprocess.run(cmd, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        derived = root / 'FlutterDerivedData'
        stat_caches = list((derived / 'SDKStatCaches.noindex').glob('*.sdkstatcache'))
        cache_lines = [line for line in result.stdout.splitlines()
                       if 'SDKStatCaches.noindex' in line]
        expected_cache = (derived / 'SDKStatCaches.noindex').resolve()
        if (result.returncode or not stat_caches or
                not cache_paths_valid(cache_lines, expected_cache) or
                not all(path.resolve().is_relative_to(expected_cache) for path in stat_caches) or
                'ClangStatCache' not in result.stdout):
            print(result.stdout[-6000:])
            raise SystemExit('External DerivedData / SDK stat-cache preflight failed')
        print('Xcode DerivedData and SDK stat-cache preflight passed under external run scratch')


if __name__ == '__main__':
    main()
