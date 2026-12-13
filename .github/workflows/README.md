# CI workflows

| Workflow | File | Trigger | Purpose |
|---|---|---|---|
| CI | `ci.yml` | `workflow_dispatch` | Package, app, native, emulator and release-preflight checks — see the breakdown below |
| Android | `android.yml` | `workflow_dispatch` | Build ARM/ARM64 APKs; on `master`, distribute only after CI passes for the same commit and only with release signing and Firebase configured; optionally prepare a signed Play bundle artifact |
| iOS | `ios.yml` | `workflow_dispatch` | Build the Rust engine staticlib, statically link it into `Runner`, produce an unsigned `Runner.app`, and (when configured) build a signed IPA and push it to Firebase App Distribution after CI passes |
| Windows | `windows.yml` | `workflow_dispatch` | Build the portable Windows x64 release zip on GitHub-hosted Windows; on master the exe and engine DLLs are signed with Azure Artifact Signing (`sign_windows`, default on) |
| Manual CodeQL security scan | `codeql-manual.yml` | `workflow_dispatch` | CodeQL analysis per language; runs only when dispatched on `master` |
| Privacy cleanup | `privacy-cleanup.yml` | `workflow_dispatch` | Dry-run (or, with `apply_retention`, apply) online retention and erasure requests through a short-lived workload-identity token; `master` only |

Third-party actions are pinned to full commit SHAs with the release in a
trailing comment; GitHub-owned `actions/*` and `github/codeql-action` follow
their major tag. Bump a pin by replacing the SHA and the comment together.
`dtolnay/rust-toolchain` is pinned to a `master` commit and takes the channel
from its `toolchain: stable` input (the ref name no longer selects it).

## `ci.yml` — test jobs

Every CI job starts independently; nothing `needs:` anything else, so the run
takes as long as its slowest leg. Long suites are split into shards so no single
leg dominates.

| Job | Runner | What it does |
|---|---|---|
| `release-preflight` | I5 Linux (`local`) or GitHub-hosted Ubuntu 24.04 (`hosted`) | Offline model/Rust-notice hashes and synthetic artifact/profile/build-number validator tests. |
| `packages` | I5 Linux or GitHub-hosted Ubuntu 24.04 | One job definition, one matrix leg per package — `backgammon_core`, `board_vision` (three shards; only the first analyzes), `lan_play`, `match_transport` — each `dart analyze --fatal-infos` + `dart test`. `fail-fast: false`, so a push that breaks two packages reports both. `lan_play` alone runs under its `-P ci` retry preset: it is the only suite that binds real sockets. |
| `engine-lint` | I5 Linux or GitHub-hosted Ubuntu 24.04 | `cargo fmt --check` and `cargo clippy -p aigammon_engine -- -D warnings` in `native/engine_shim`, beside `engine` rather than in front of it. |
| `engine` | I5 Linux or GitHub-hosted Ubuntu 24.04 | `cargo build --release` and `cargo test --release` in `native/engine_shim`, then `engine_bindings` analyze, unit tests, and `dart test -P engine` against the freshly built `.so` with the production nets. |
| `app-analyze` | I5 Linux or GitHub-hosted Ubuntu 24.04 | `flutter analyze`, once, on its own short leg. |
| `app` | I5 Linux or GitHub-hosted Ubuntu 24.04 | `flutter test -x golden`, in three shards split by test file (every `*_test.dart` in exactly one shard). The goldens are excluded here on purpose and run in `goldens` instead; between the two jobs the app suite is covered whole. |
| `goldens` | I5 Windows or GitHub-hosted Windows Server 2025 | `flutter test --tags golden` over only the files that call `matchesGoldenFile`, on a **pinned** Flutter version. The golden PNGs are Windows-generated and the comparison is byte-for-byte, so the runner compares like with like rather than needing a tolerance wide enough to swallow a real regression. |
| `rules` | I5 Linux or GitHub-hosted Ubuntu 24.04 | **Emulator leg 1**, and first: the `firestore.rules` mocha suite against a firestore-only emulator. Seconds, so a broken rules file goes red within a minute. |
| `online` | I5 Linux or GitHub-hosted Ubuntu 24.04 | `online_client` analyze + unit tests, then **emulator legs 2–4** inside one `firebase emulators:exec` (`firebase/ci-emulator-suites.sh`): the `online_client -P emulator` transport suite, the app's two-client E2E on the real-time listener path, and that same E2E once more with `AIGAMMON_E2E_LISTEN=0` so the polling fallback is actually exercised. The heaviest leg — Node + Java + Flutter (whose `dart` serves the Dart steps). |

`firebase-tools` is pinned to the same exact version (`15.25.1`) in `rules` and
`online`; the two must not drift onto different emulator versions. Both cache
the emulator JARs under a key named for that pin.

All Flutter test and distribution jobs use **Flutter 3.44.8**, including the
golden tests. Upgrade those pins together and regenerate goldens deliberately.

`ci.yml` accepts a `runner` input. `hosted` (the default) uses GitHub-hosted
Ubuntu 24.04 and Windows Server 2025. Select `local` to use the registered I5
Linux and Windows runners when their listeners and capacity controller are
healthy. Android release builds use the same hosted-by-default selection. The
manually dispatched Windows release build uses GitHub-hosted Windows; the
privacy-cleanup workflow remains on I5. iOS builds default to the Mac mini with
Xcode 27.2 and can select GitHub-hosted `xcode-27`, pinned to Xcode 27.2, as a
fallback. Both options meet the iOS 27 SDK requirement for App Store exports.

## Distribution is gated on CI

These workflows are dispatched manually for a selected ref. Dispatch `ci.yml`
and then `android.yml` or `ios.yml` for the same commit. Each mobile workflow's
`Wait for CI to pass on this commit` step (`.github/scripts/wait-for-ci.sh`)
polls the `workflow_dispatch` CI run for that SHA and fails unless it concluded
`success`; Firebase tester distribution runs only after that gate, regardless
of which build finishes first. Android does not upload to Google Play: a signed
Play bundle is produced as an artifact for the Publishing session to verify and
upload.

Trust boundaries:

* There are no `push`, `pull_request`, `workflow_run` or `pull_request_target`
  triggers. CI and release builds start only when explicitly dispatched.
* Release signing and Firebase configuration are supplied only when the
  selected ref is `master`. A feature-branch dispatch builds without release
  credentials; it cannot produce a Play bundle that passes the signing gate or
  distribute to testers.
* If CI fails, rerun CI for the same SHA and then rerun the mobile workflow;
  the earlier mobile run has already failed its distribution gate.
* Android and iOS use the shared `+N` build sequence in `app/pubspec.yaml`.
  Android encodes the app version and sequence into its Play version code;
  iOS uses the sequence as its build number. Neither depends on workflow run
  counters or separately entered platform values.

CI and mobile workflows key concurrency by commit, so a newer commit does not
cancel a build for a different SHA. The mobile workflows cancel an earlier
dispatch for the same SHA if it is still running.

All workflows declare least-privilege `permissions` (the mobile workflows add
`actions: read` for the CI gate) and per-job `timeout-minutes`.

## Caching

| What | Where | Key |
|---|---|---|
| Rust `target/` + registry | engine, android, ios (`Swatinem/rust-cache`) | toolchain + `Cargo.lock` |
| Flutter SDK + pub cache | every Flutter job (`subosito/flutter-action` `cache: true`) | Flutter version |
| Dart pub cache | package/engine/online jobs | `packages/*/pubspec.yaml` (no lockfiles are committed) |
| Gradle wrapper + caches | android | Gradle files + `app/pubspec.lock`, prefix fallback |
| SwiftPM repositories + `DerivedData/*/SourcePackages` | ios | exact `Package.resolved` + Xcode version (no prefix fallback: the dependency inventory scans DerivedData) |
| npm | privacy monitor, rules | `package-lock.json` |

Actions caches are scoped by runner OS and dependency inputs, not by app
secrets; cache contents do not carry signing or Firebase credentials.

## `android.yml` — how it builds

1. Checks out with `submodules: recursive` (the engine needs `native/wildbg`).
2. Installs the Rust Android targets + `cargo-ndk`, then installs NDK
   `28.2.13676358` via `sdkmanager` and points `ANDROID_NDK_HOME` at it. That
   revision is also pinned literally as `ndkVersion` in
   `app/android/app/build.gradle.kts` — **edit the two together**, or the engine
   is cross-compiled against one NDK and packaged for another.
3. `cargo ndk -t arm64-v8a -t armeabi-v7a -o app/android/app/src/main/jniLibs build --release`
   cross-compiles `libaigammon_engine.so` straight into the Flutter jniLibs
   layout. At runtime the app loads it with
   `DynamicLibrary.open('libaigammon_engine.so')`. **Two ABIs, not three:**
   x86_64 devices/emulators are outside this distribution target set.
4. `flutter build apk --release --target-platform android-arm,android-arm64`,
   producing one ARMv7/ARM64 `app-release.apk` with the same version code as the
   optional AAB. Split APKs are deliberately avoided because Flutter adds ABI
   offsets that would make a later bundle appear to be a version downgrade.
   Flutter otherwise defaults to all three ABIs, independently of which Rust
   libraries exist. The workflow inspects each finished APK for its engine
   library before uploading artifacts.
5. Uploads the universal APK as the `aigammon-apk` artifact, and distributes it
   to the testers group when configured.
   Firebase distribution requires both Firebase credentials and release signing.

### Preparing a Google Play bundle

Manually dispatch Android with **build_appbundle = true** to also build a signed
ARM/ARM64 `.aab`. All four Android signing secrets are mandatory for this option;
the workflow fails clearly if they are missing. The result and its separate
Dart symbols are saved in `aigammon-play-bundle-<run number>`. This prepares an
artifact only; it does not submit to Google Play. APK tester distribution still
runs when configured. Complete [release readiness](../../docs/release-readiness.md)
before a store submission.

### Signing

Release signing is **repository-secret gated**, like the Firebase and iOS paths.
The `Configure release signing` step decodes the upload keystore and writes
`app/android/key.properties`; `app/android/app/build.gradle.kts` picks it up and
selects the real `release` signing config. Both files are deleted again by an
`always()` step once the last Gradle invocation has finished, so they do not
linger in the persistent runner's workspace. When the secrets are absent the step
prints a `::warning::` and Gradle falls back to Flutter's **debug** keystore, so
the job stays green — but that APK cannot be published and is not automatically
distributed to testers. This keeps a temporary runner's debug key from creating
an install that the next signed build cannot update in place.

Four secrets, all required together:

| Secret | Value |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | base64 of the upload `.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | keystore password |
| `ANDROID_KEY_ALIAS` | `freevia-backgammon-buddy-upload` |
| `ANDROID_KEY_PASSWORD` | key password |

Full instructions — including how to generate your own keystore — are in
**`app/android/KEYSTORE_SETUP.md`**. `app/test/android_signing_test.dart` guards
the wiring.

### Neural nets

The production ONNX nets ship as Flutter **assets** (`app/assets/nets/`), so the
APK bundles them automatically. No CI work is needed for nets.

## `ios.yml` — how it builds

Runs on the Mac mini with Xcode **27.2** by default, or on GitHub-hosted
`xcode-27` with Xcode **27.2** when `runner: hosted` is selected
(`XCODE_VERSION` in `ios.yml`; Rust cross-compilation to `aarch64-apple-ios`
and the Xcode build both need macOS). Bump the image and Xcode together.

On the Mac mini each run gets a private directory under
`/Volumes/MacMini Work/Tmp` (`tool/prepare_ios_runner_storage.py`). The job's
final step removes that run's scratch, including Cargo and pub directories;
their post-job caches are disabled on this runner. It does not prune other
runs or shared caches. Xcode intermediates and module caches also live in that
run directory, so dependency scans cannot reuse paths to deleted earlier runs.
A cleanup step removes the signing keychain and installed provisioning profile
after export, including when the run fails or is cancelled.

The Mac mini requires a pre-provisioned, verified persistent Flutter engine
cache under `/Volumes/MacMini Work/engine-cache/backgammon-buddy-ios`.
The cache key includes the pinned Flutter and engine revisions, SDK versions,
architecture, engine build script, cache verifier and patches. Master reads
only the master scope; other refs can read their own scope or master. Every hit
is checked against its recorded output hashes, pinned source tree and patch.
If the key is missing or verification fails, the Mac job stops before cloning
or deleting anything. Cache provisioning is a separate, controlled operation;
do not copy an untrusted branch cache into the master scope. Changes to keyed
inputs require a newly provisioned matching entry. GitHub-hosted runs retain
the existing build-from-source behavior.

1. Checks out with `submodules: recursive` (the engine needs `native/wildbg`).
2. Installs the Rust `aarch64-apple-ios` target and builds the engine staticlib:
   `cargo build --release --target aarch64-apple-ios` in `native/engine_shim`,
   with `IPHONEOS_DEPLOYMENT_TARGET=15.0` so C objects in Rust dependencies do
   not inherit the runner SDK's newer default. GNUbg uses the same minimum.
3. Copies `libaigammon_engine.a` to **`app/ios/Frameworks/`** — the path the
   `-force_load` in `app/ios/Flutter/Release.xcconfig` expects. Unlike Android
   (a `.so` opened by path at runtime), iOS forbids `dlopen`, so the engine is
   linked **statically** into `Runner` and its symbols are resolved at runtime
   via `DynamicLibrary.process()`. See `native/README.md` "iOS".
4. `flutter build ios --release --no-codesign` prepares the release app. Same
   online-play dart-defines as `android.yml` (repo **variables**
   `AIGAMMON_FIREBASE_PROJECT` / `AIGAMMON_FIREBASE_API_KEY`). CI inspects the
   executable's Mach-O export trie and fails if any of the 11 required native
   engine exports (including all Dart FFI lookups) are missing.
   Online REST traffic uses `cupertino_http`/Apple `URLSession`; iOS Firestore
   listeners use bounded REST polling instead of Dart gRPC. The pinned Flutter
   engine is built with `--no-dart-secure-socket`, which compiles out Dart's
   OpenSSL-backed secure-socket implementation. Retained Dart entrypoint names
   resolve to unsupported stubs and are informational in the AOT audit; CI
   separately checks the engine profile plus app Mach-O files, symbols, and
   linker maps for third-party TLS/crypto implementations. The app declares
   `ITSAppUsesNonExemptEncryption=false` for this OS-only transport profile.
5. Xcode creates an unsigned `.xcarchive` on every run, including PRs. CI audits
   the archive's executable and checks its dSYM. When signing inputs are
   configured, export signs this same archive; no provisioning profile is
   passed to archive targets.
6. `Runner.app` is a directory tree with internal symlinks, so the archived app
   is packaged with `ditto -c -k --keepParent` (upload-artifact mangles the
   symlinks otherwise). Build binaries, symbols, and dependency evidence are
   uploaded only when the manual `publish_artifacts` input is explicitly enabled.
   Because the repository is public, anyone can download those artifacts.

> An **unsigned `.app` cannot be installed on an iPhone.** Signing is the
> user-gated step below; without the secrets, CI stops after the unsigned
> build.

### Signing + Firebase distribution (secret-gated)

Signing requires a certificate, password, selected distribution profile and an
explicit release build-number baseline (see below). Firebase distribution is a
separate ad-hoc-only gate requiring `FIREBASE_IOS_APP_ID` and
`FIREBASE_SERVICE_ACCOUNT`. When signing is configured, the
workflow imports the certificate into a throwaway keychain, installs the
provisioning profile, derives the team id / profile name / UUID from the profile
itself (nothing hard-coded), and writes an `ExportOptions.plist` for an
**ad-hoc** export by default. Manual dispatch can select **app-store-connect**
and use `IOS_APP_STORE_PROFILE_BASE64`; this creates an export-only artifact and
never submits it or distributes it to Firebase. Missing store signing inputs
fail instead of falling back to an ad-hoc profile. The profile validator checks
expiry, bundle/team identity and release/distribution type; `plistlib` escapes
profile names correctly. It compiles with Flutter, creates an **unsigned
archive** on every run, then lets `xcodebuild -exportArchive` sign that same
Runner app with the selected profile. Signing during archive used to pass the
app's profile as a global build setting; Swift package resource bundles
inherited it and failed because those bundles cannot use the app profile.
Deferring signing to export avoids that target leakage. `Release.xcconfig` also
sets `STRIP_STYLE=non-global`
because Xcode's default archive stripping removed symbols used by
`DynamicLibrary.process()` even though the ordinary Flutter release build kept
them. The final exported IPA is checked again for all 11 symbols before it can
be uploaded as `aigammon-ios-<export-method>-<run>`. Only configured ad-hoc
exports are distributed to the Firebase **`testers`** group. Binary, IPA,
symbol and dependency-evidence uploads are disabled by default and require
`publish_artifacts=true`; they are publicly downloadable in this public
repository. A store upload should be handled by the Publishing session after
the candidate has been reviewed.

The macOS job uses exact-pinned `firebase-tools@15.25.1` on Node 22 for ad-hoc
distribution. The Linux-only Docker action used by Android cannot execute on a
macOS runner. The CLI authenticates through a temporary mode-0600 service-account
file referenced by `GOOGLE_APPLICATION_CREDENTIALS`, removed on shell exit; the
install step receives no credential. See [Firebase's iOS CLI guide](https://firebase.google.com/docs/app-distribution/ios/distribute-cli)
and [service-account authentication](https://firebase.google.com/docs/app-distribution/authenticate-service-account?platform=ios).

| Secret | What it is |
|---|---|
| `IOS_CERT_P12_BASE64` | base64 of the **Apple Distribution** certificate exported as a `.p12` |
| `IOS_CERT_PASSWORD` | the password set when exporting that `.p12` |
| `IOS_PROVISIONING_PROFILE_BASE64` | base64 of the **ad-hoc** `.mobileprovision` (expected profile name `aigammon-adhoc`, bundle id `org.freevia.backgammonbuddy`, with tester device UDIDs) |
| `IOS_APP_STORE_PROFILE_BASE64` | base64 of the App Store distribution profile; used only by manual `app-store-connect` export |
| `FIREBASE_IOS_APP_ID` | the iOS App ID from the Firebase console (`1:…:ios:…`) |

Producing these requires an **Apple Developer Program** membership and is done
by hand once. The exact enrollment, profile-creation, export, base64-encoding,
and Firebase-console steps live in **`firebase/DEPLOY.md` → "iOS distribution"**.

## Firebase App Distribution setup

The distribution step is **secret-gated**: it runs only when both
`FIREBASE_SERVICE_ACCOUNT` and `FIREBASE_ANDROID_APP_ID` repository secrets are
present. Until then the job builds and uploads the APK artifact and logs a clear
"skipping distribution" message. To enable distribution:

1. **Register the Android app in Firebase.** In the
   [Firebase console](https://console.firebase.google.com/project/backgammon-buddy-freevia)
   open **Project overview → Add app → Android** and register package name
   `org.freevia.backgammonbuddy`. You do **not** need to download or commit
   `google-services.json` for distribution: App Distribution
   of a raw APK only needs the App ID + a service account. Optional in-app
   Firebase telemetry is configured separately and requires user consent. Copy the generated
   **App ID** — it looks like `1:1234567890:android:abcdef0123456789`.

2. **Create the testers group.** In **Release & Monitor → App Distribution →
   Testers & Groups**, create a group whose alias is exactly **`testers`**
   (the workflow passes `groups: testers`) and add tester emails.

3. **Create a service account key.** In **Project settings → Service accounts**,
   use the **Firebase Admin SDK** service account and **Generate new private
   key** to download a JSON file. (For least privilege you can instead create a
   dedicated service account in Google Cloud IAM granted the **Firebase App
   Distribution Admin** role and download its key.)

4. **Add the GitHub secrets** (repo **Settings → Secrets and variables →
   Actions → New repository secret**):
   - `FIREBASE_ANDROID_APP_ID` — the App ID from step 1 (`1:…:android:…`).
   - `FIREBASE_SERVICE_ACCOUNT` — the **entire contents** of the service-account
     JSON file from step 3 (paste the JSON as the secret value).

Once both secrets exist, the next run of `android.yml` distributes the release
APK to the `testers` group automatically.

## Debug symbols (release builds)

Both release builds pass `--obfuscate --split-debug-info=build/symbols/<platform>`.
That shrinks the binary and removes Dart symbol names from it — which means a
stack trace from a shipped build is **unreadable until it is symbolicated**.

Each build therefore uploads its symbols as their own artifact, keyed by run
number (record its resolved `BUILD_NUMBER` with the release), so a trace can
be matched to the exact build that produced it:

| Artifact | From |
|---|---|
| `aigammon-symbols-android-<run>` | `android.yml` |
| `aigammon-symbols-ios-<run>` | `ios.yml` |
| `aigammon-native-symbols-android-<run>` | Unstripped Rust engine shared libraries with release line tables |
| `aigammon-ios-archive-symbols-<run>` | Archive dSYMs (`ios.yml`, only with `publish_artifacts`) |

Preserve these outside GitHub's artifact retention window. Native symbol upload
and a deliberately symbolicated test crash remain acceptance steps; producing an
artifact does not verify that Firebase can resolve it.

## Shared build numbers

Every release sequence is committed in the `+N` suffix of `app/pubspec.yaml`.
Both mobile workflows read that same value. Apple uses `N` as its build number;
Android encodes it as `major * 100000000 + minor * 1000000 + patch * 1000 + N`
for the Google Play version code, so either platform can be uploaded
independently without drifting counters.
Before incrementing `N`, the release owner must verify it exceeds the latest
uploaded build on both stores. This tool checks format and range, not store
history. Artifact names remain keyed by the workflow run.

## Native artifact checks

`python tool/release_preflight.py` verifies model blob provenance and locked Rust
notices without a toolchain or network. Android builds also call it with each
APK/AAB: it verifies actual engine ABIs and all bundled ELF64 LOAD/RELRO segment
alignment; APKs additionally run SDK `zipalign -v -c -P 16 4`. Device page-size
testing and AAB-to-installed-split inspection remain necessary. Run
`python -m unittest discover -s tool -p test_release_tools.py` for parser tests.

To read a trace a tester copied out of **Settings → Diagnostics** (see
`app/lib/diagnostics/crash_log.dart`):

```bash
# download and unzip the matching symbols artifact first
flutter symbolize -d <symbols-dir>/app.android-arm64.symbols -i trace.txt
```

Obfuscation also means `runtimeType.toString()` no longer returns real class
names. The only uses in this repo are diagnostic string interpolation, so the
effect is degraded log text, not changed behaviour — nothing dispatches on it.
