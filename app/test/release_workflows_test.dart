import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Source-level guards for release-only boundaries. These do not replace a
/// native build: the workflows also inspect the engine inside each artifact.
void main() {
  String workflow(String name) =>
      File('../.github/workflows/$name.yml').readAsStringSync();

  test('first-party actions use Node 24-compatible majors consistently', () {
    final sources = Directory('../.github/workflows')
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.yml'))
        .map((file) => file.readAsStringSync())
        .join('\n');
    final uses = RegExp(
      r'^\s*uses: actions/(checkout|setup-node|cache|setup-java|upload-artifact)@([^\s]+)(?:\s+#\s+(v[^\s]+))?',
      multiLine: true,
    ).allMatches(sources);
    expect(uses, isNotEmpty);
    for (final match in uses) {
      final action = match.group(1)!;
      final reference = match.group(2)!;
      final commentVersion = match.group(3);
      final expectedMajor = switch (action) {
        'checkout' => 'v7',
        'setup-node' => 'v7',
        'cache' => 'v6',
        'setup-java' => 'v6',
        'upload-artifact' => 'v7',
        _ => fail('Unexpected action $action'),
      };
      if (RegExp(r'^[0-9a-f]{40}$').hasMatch(reference)) {
        expect(
          commentVersion,
          startsWith(expectedMajor),
          reason: '$action SHA pin $reference must identify $expectedMajor',
        );
      } else {
        expect(
          reference,
          expectedMajor,
          reason: '$action must use $expectedMajor across workflows',
        );
      }
    }

    final privacy = File(
      '../.github/workflows/privacy-cleanup.yml',
    ).readAsStringSync();
    expect(
      privacy,
      contains(
        'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1',
      ),
    );
    expect(
      privacy,
      contains(
        'actions/setup-node@949feb2413d6458794dcd2491c4babbbce0c15c1 # v7.1.0',
      ),
    );
  });

  test('release jobs use their designated runners', () {
    final android = workflow('android');
    expect(android, contains("inputs.runner == 'hosted'"));
    expect(android, contains("'ubuntu-24.04'"));
    expect(android, contains("'backgammon-buddy-i5-linux'"));
    expect(android, contains('options: [local, hosted]'));
    expect(android, contains('default: local'));
    expect(android, contains('actions/setup-java@v6'));
    expect(android, contains('java-version: 21'));

    final windows = workflow('windows');
    final windowsLabels = RegExp(
      r'^\s*runs-on:\s*([^\s]+)',
      multiLine: true,
    ).allMatches(windows).map((match) => match.group(1)!);
    expect(windowsLabels, everyElement('windows-latest'));
    expect(windows, contains('Verify MSVC ATL headers for Windows plugins'));
    expect(windows, contains('Microsoft.VisualStudio.Component.VC.ATL'));
    expect(
      windows.indexOf('Verify MSVC ATL headers for Windows plugins'),
      lessThan(windows.indexOf('Build Windows checker engine')),
    );
    expect(
      windows,
      contains('msys2/setup-msys2@3c51bf698df1e37b2261f53cb67797b97761185c'),
    );
    expect(windows, contains('msystem: UCRT64'));
    expect(windows, contains('mingw-w64-ucrt-x86_64-cmake'));
    expect(windows, contains('mingw-w64-ucrt-x86_64-ninja'));
    expect(windows, contains('mingw-w64-ucrt-x86_64-gcc'));
    expect(windows, contains('ucrt64\\bin'));
    expect(
      windows,
      contains('NuGet/setup-nuget@fd55a6f3b34392fa83fde1454582407d8c714123'),
    );
    expect(windows, contains("nuget-version: '7.9.0'"));
    expect(
      windows.indexOf(
        'NuGet/setup-nuget@fd55a6f3b34392fa83fde1454582407d8c714123',
      ),
      lessThan(windows.indexOf('flutter build windows --release --no-pub')),
    );

    final privacy = workflow('privacy-cleanup');
    final privacyLabels = RegExp(
      r'^\s*runs-on:\s*([^\s]+)',
      multiLine: true,
    ).allMatches(privacy).map((match) => match.group(1)!);
    expect(privacyLabels, everyElement('backgammon-buddy-i5-linux'));

    final ci = workflow('ci');
    expect(ci, contains('options: [local, hosted]'));
    expect(ci, contains('default: local'));
    expect(ci, contains("inputs.runner == 'hosted' && 'ubuntu-24.04'"));
    expect(ci, contains("inputs.runner == 'hosted' && 'windows-2025'"));
    expect(ci, contains("'backgammon-buddy-i5-linux'"));
    expect(ci, contains("'backgammon-buddy-i5-windows'"));

    final ios = workflow('ios');
    expect(ios, contains("inputs.runner == 'macmini'"));
    expect(ios, contains("'backgammon-buddy-macmini'"));
    expect(ios, contains("'macos-26'"));
  });

  test('Freevia mobile identity agrees across builds and signing validation', () {
    const identity = 'org.freevia.backgammonbuddy';
    final android = File('android/app/build.gradle.kts').readAsStringSync();
    expect(android, contains('namespace = "$identity"'));
    expect(android, contains('applicationId = "$identity"'));
    expect(
      File(
        'android/app/src/main/kotlin/org/freevia/backgammonbuddy/MainActivity.kt',
      ).readAsStringSync(),
      startsWith('package $identity'),
    );
    final ios = File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
    final bundles = RegExp(
      r'PRODUCT_BUNDLE_IDENTIFIER = ([^;]+);',
    ).allMatches(ios).map((match) => match.group(1)).toSet();
    expect(bundles, {identity, '$identity.RunnerTests'});
    expect(workflow('android'), contains('--arg package_name "$identity"'));
    expect(
      File('../tool/ios_export_options.py').readAsStringSync(),
      contains("BUNDLE = '$identity'"),
    );
  });

  test('iOS distribution uses native CLI and retains ad-hoc signing gates', () {
    final source = workflow('ios');
    // Dedicated pinned image and pinned Xcode avoid silent image drift.
    expect(source, contains("runs-on: \${{ inputs.runner == 'macmini'"));
    expect(source, contains("|| 'macos-26' }}"));
    expect(source, contains('DEVELOPER_DIR:'));
    expect(source, contains('Selected Xcode developer directory is missing'));
    expect(source, contains('Expected Xcode \$XCODE_VERSION, found'));
    expect(
      source,
      isNot(contains('uses: wzieba/Firebase-Distribution-Github-Action')),
    );
    expect(source, contains('firebase-tools@15.25.1'));
    final distribute = RegExp(
      r'      - name: Distribute IPA to Firebase App Distribution\r?\n'
      r'        if: ([^\r\n]+)',
    ).firstMatch(source)!.group(1)!;
    expect(
      distribute,
      "steps.ios.outputs.has_signing == 'true' && "
      "steps.ios.outputs.has_distribution == 'true'",
    );
    expect(source, contains("if [ \"\$EXPORT_METHOD\" = 'ad-hoc' ]"));
    expect(source, contains('export GOOGLE_APPLICATION_CREDENTIALS'));
    expect(
      source,
      contains('trap \'rm -f "\$GOOGLE_APPLICATION_CREDENTIALS"\' EXIT'),
    );
    expect(
      source,
      contains('firebase appdistribution:distribute "\$IPA_PATH"'),
    );
  });

  test('manual privileged builds require a trusted master ref', () {
    for (final name in ['android', 'ios']) {
      final source = workflow(name);
      // Both release workflows are manual-only. Dispatch can choose a branch,
      // so all release secrets are gated on the trusted master ref.
      expect(
        source,
        matches(RegExp(r'^on:\r?\n  workflow_dispatch:', multiLine: true)),
      );
      expect(source, isNot(matches(RegExp(r'^  push:', multiLine: true))));
      expect(
        source,
        isNot(matches(RegExp(r'^  pull_request:', multiLine: true))),
      );
      expect(source, isNot(contains('workflow_run:')));
      expect(source, isNot(contains('pull_request_target')));
      final references = RegExp(
        r'\$\{\{([^}]*secrets\.[^}]*)\}\}',
      ).allMatches(source).map((match) => match.group(1)!.trim()).toList();
      expect(references, isNotEmpty);
      for (final reference in references) {
        if (reference.startsWith("github.ref == 'refs/heads/master' && ")) {
          expect(reference, contains('secrets.'));
          expect(reference, endsWith("|| ''"));
        } else {
          // Firebase App Distribution uses direct secret references in a
          // separate job. That entire job is master-only and also requires
          // both Firebase configuration and release signing.
          expect(name, 'android');
          expect(
            source,
            contains(
              "if: github.ref == 'refs/heads/master' && needs.apk.outputs.has_firebase",
            ),
          );
        }
      }
    }
  });

  test('tester distribution waits for CI to pass on the same commit', () {
    final gate = File('../.github/scripts/wait-for-ci.sh').readAsStringSync();
    expect(gate, contains('--workflow ci.yml'));
    expect(gate, contains('--commit "\$SHA"'));
    expect(gate, contains('--event workflow_dispatch'));
    expect(gate, contains('if [ "\$conclusion" = success ]; then'));
    for (final (name, distribute) in [
      ('android', '      - name: Distribute to Firebase App Distribution'),
      ('ios', '      - name: Node for macOS Firebase distribution'),
    ]) {
      final source = workflow(name);
      final wait = source.indexOf(
        '      - name: Wait for CI to pass on this commit',
      );
      expect(wait, isNonNegative, reason: '$name must gate distribution');
      expect(wait, lessThan(source.indexOf(distribute)));
      final waitIf = RegExp(
        r'      - name: Wait for CI to pass on this commit\r?\n'
        r'        if: ([^\r\n]+)',
      ).firstMatch(source)!.group(1)!;
      expect(
        waitIf,
        name == 'android'
            ? "github.event_name == 'workflow_dispatch'"
            : startsWith(
                "github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/master' && ",
              ),
      );
      expect(
        source.substring(wait),
        contains('run: bash .github/scripts/wait-for-ci.sh'),
      );
    }
    // A master CI run must never be cancelled by a later push, or the gate
    // for the earlier commit could never pass.
    expect(
      workflow('ci'),
      contains(
        "cancel-in-progress: \${{ github.event_name == 'pull_request' }}",
      ),
    );
  });

  test('every Android artifact targets only ABIs with a compiled engine', () {
    final source = workflow('android');
    expect(source, contains('-t arm64-v8a -t armeabi-v7a'));
    for (final kind in ['apk', 'appbundle']) {
      final command = RegExp(
        'flutter build $kind([\\s\\S]*?)\\\$DEFINES',
      ).firstMatch(source)!.group(1)!;
      expect(
        command,
        contains('--target-platform android-arm,android-arm64'),
        reason: 'Flutter defaults include x86_64 without its Rust engine',
      );
    }
    expect(source, contains('"lib/\$ABI/libaigammon_engine.so"'));
    expect(source, contains('"base/lib/\$ABI/libaigammon_engine.so"'));
  });

  test('universal release packaging filters transitive unsupported ABIs', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final filters = gradle.substring(gradle.indexOf('androidComponents {'));
    expect(filters, contains('finalizeDsl { dsl ->'));
    expect(filters, contains('dsl.defaultConfig.ndk.abiFilters.clear()'));
    expect(filters, contains('if (buildType.name == "release")'));
    expect(filters, contains('buildType.ndk.abiFilters.clear()'));
    expect(
      filters,
      contains(
        'buildType.ndk.abiFilters.addAll(setOf("armeabi-v7a", "arm64-v8a"))',
      ),
    );
    expect(filters, contains('buildType.ndk.abiFilters.addAll(flutterAbis)'));
  });

  test(
    'APK and AAB share a build number without Flutter ABI version offsets',
    () {
      final source = workflow('android');
      expect(
        source,
        isNot(contains('flutter build apk --release --split-per-abi')),
      );
      for (final kind in ['apk', 'appbundle']) {
        final command = RegExp(
          'flutter build $kind([\\s\\S]*?)\\\$DEFINES',
        ).firstMatch(source)!.group(1)!;
        expect(command, contains('--build-number="\$BUILD_NUMBER"'));
        expect(command, isNot(contains('--split-per-abi')));
      }
      expect(
        source,
        contains('--android build/app/outputs/flutter-apk/app-release.apk'),
      );
      expect(
        source,
        contains('path: app/build/app/outputs/flutter-apk/app-release.apk'),
      );
    },
  );

  test('debug signing cannot reach automatic tester distribution', () {
    final source = workflow('android');
    expect(
      source,
      contains(
        "if: github.ref == 'refs/heads/master' && needs.apk.outputs.has_firebase == 'true' && needs.apk.outputs.has_signing == 'true'",
      ),
    );
    expect(source, contains('Require release signing for a Play bundle'));
    expect(
      source,
      contains(
        "inputs.build_appbundle && "
        "steps.signing.outputs.has_signing != 'true'",
      ),
    );
  });
}
