#!/usr/bin/env bash
set -euo pipefail

: "${RUNNER_TEMP:?RUNNER_TEMP is required}"
: "${GITHUB_WORKSPACE:?GITHUB_WORKSPACE is required}"
# Used only after the long engine build; fail in seconds rather than an hour in.
: "${FLUTTER_ROOT:?FLUTTER_ROOT is required (set by the Flutter setup step)}"
BUILD_TEMP="${BGB_BUILD_TEMP:-$RUNNER_TEMP}"

# The fetches below pull from GitHub and chromium.googlesource.com; one dropped
# connection used to discard the whole job. Each retried command is idempotent.
retry() {
  local attempt
  for attempt in 1 2 3; do
    if "$@"; then
      return 0
    fi
    if [ "$attempt" -lt 3 ]; then
      echo "Attempt $attempt failed: $*; retrying in $(( attempt * 20 ))s" >&2
      sleep $(( attempt * 20 ))
    fi
  done
  echo "Giving up after 3 attempts: $*" >&2
  return 1
}

FLUTTER_SOURCE="$BUILD_TEMP/flutter-engine-source"
DEPOT_TOOLS="$BUILD_TEMP/depot_tools"
ENGINE_SOURCE="$FLUTTER_SOURCE/engine/src"
PROFILE="$BUILD_TEMP/flutter-engine-build-profile.txt"

flutter --version --machine > "$BUILD_TEMP/flutter-version.json"
FRAMEWORK_REVISION="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["frameworkRevision"])' "$BUILD_TEMP/flutter-version.json")"
ENGINE_REVISION="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["engineRevision"])' "$BUILD_TEMP/flutter-version.json")"

DEPOT_TOOLS_REVISION=a20039648c0de69d8156906b18052bd47e9bf230
ENGINE_PATCH="$GITHUB_WORKSPACE/tool/patches/flutter-ios-commoncrypto-cache-hash.patch"
DEPOT_TOOLS_GSUTIL_PATCH="$GITHUB_WORKSPACE/tool/patches/depot-tools-gsutil-vpython-absolute.patch"
SDK_OVERLAY_JSON="$BUILD_TEMP/sdk-stub-overlay.json"
FLUTTER_ENGINE_STAMP="$FLUTTER_ROOT/bin/cache/engine.stamp"
DART_SDK="$FLUTTER_ROOT/bin/cache/dart-sdk"

set_engine_paths() {
  ENGINE_SOURCE="$FLUTTER_SOURCE/engine/src"
  HOST_OUT="$ENGINE_SOURCE/out/host_release_arm64"
  IOS_ARGS="$ENGINE_SOURCE/out/ios_release/args.gn"
  IOS_GEN_SNAPSHOT="$ENGINE_SOURCE/out/ios_release/clang_arm64/gen_snapshot"
}
set_engine_paths

# ---------------------------------------------------------------------------
# Engine cache (Mac mini only).
#
# The engine build is ~25-30 minutes of the Mac mini's iOS run and its output
# depends only on the inputs hashed into ENGINE_CACHE_KEY below, so a finished
# engine tree is kept on the runner's work volume and reused while those inputs
# are unchanged. It is enabled by BGB_ENGINE_CACHE_DIR, which ios.yml sets only
# for the persistent Mac mini; hosted runs always build from source.
#
# Normal jobs read their ref's scope, then master's; master reads only master's.
# Only the separately dispatched master-only bootstrap may write a new entry.
#
# Each entry records SHA-256 digests of the engine outputs the app build uses,
# checked before every reuse; the engine patch must also still reverse-apply to
# the cached source. An entry that fails either check is left untouched. On
# the Mac mini, a cache miss fails closed rather than checking out a new engine
# tree for each run. The profile records whether the engine came from the cache
# and the same
# revision, tree and patch checks run on both paths.
# ---------------------------------------------------------------------------
ENGINE_CACHE_STATE=disabled
ENGINE_CACHE_KEY=
ENGINE_CACHE_ENTRY=
ENGINE_CACHE_ROOT="${BGB_ENGINE_CACHE_DIR:-}"
ENGINE_BOOTSTRAP="${BGB_ENGINE_CACHE_BOOTSTRAP:-false}"
if [ "${BGB_REQUIRE_ENGINE_CACHE:-false}" = true ] && [ -z "$ENGINE_CACHE_ROOT" ]; then
  echo '::error::The Mac mini requires a persistent Flutter engine cache directory.'
  exit 1
fi
# Derived from the ref this run builds, never taken from the environment.
if [ "${GITHUB_REF:-}" = refs/heads/master ]; then
  ENGINE_CACHE_SCOPE=master
else
  ENGINE_CACHE_SCOPE="ref-$(printf '%s' "${GITHUB_REF_NAME:-unknown}" | tr -c 'A-Za-z0-9._-' '-')"
fi

engine_cache_key() {
  {
    echo 'format=1'
    echo "framework_revision=$FRAMEWORK_REVISION"
    echo "engine_revision=$ENGINE_REVISION"
    echo "depot_tools_revision=$DEPOT_TOOLS_REVISION"
    echo "xcode=$(xcodebuild -version | tr '\n' ' ')"
    echo "ios_sdk=$(xcrun --sdk iphoneos --show-sdk-version)"
    echo "macos_sdk=$(xcrun --sdk macosx --show-sdk-version)"
    echo "host_arch=$(uname -m)"
    # Everything in this repository that shapes the engine build.
    (cd "$GITHUB_WORKSPACE" && shasum -a 256 \
      tool/build_flutter_ios_engine.sh \
      tool/ios_engine_cache.sh \
      tool/ios_sdk_stub_overlay.py \
      tool/patches/flutter-ios-commoncrypto-cache-hash.patch \
      tool/patches/depot-tools-gsutil-vpython-absolute.patch)
  } | shasum -a 256 | awk '{print $1}'
}

# shellcheck source=tool/ios_engine_cache.sh
source "$GITHUB_WORKSPACE/tool/ios_engine_cache.sh"

engine_output_digests() {
  (
    cd "$ENGINE_SOURCE/out"
    {
      find ios_release host_release_arm64 -maxdepth 1 -type f \
        ! -name '.ninja_log' ! -name '.ninja_deps'
      find ios_release/Flutter.xcframework -type f
      find ios_release -maxdepth 1 -type d -name 'flutter_patched_sdk*' \
        -exec find {} -type f \;
      echo ios_release/clang_arm64/gen_snapshot
      echo host_release_arm64/gen/const_finder.dart.snapshot
    } | LC_ALL=C sort -u | while IFS= read -r file; do
      shasum -a 256 "$file"
    done
  )
}

if [ -n "$ENGINE_CACHE_ROOT" ]; then
  ENGINE_CACHE_KEY="$(engine_cache_key)"
  ENGINE_CACHE_STATE=miss
  echo "Flutter engine cache key: $ENGINE_CACHE_KEY (scope $ENGINE_CACHE_SCOPE)"
  CANDIDATES="$ENGINE_CACHE_SCOPE"
  if [ "$ENGINE_CACHE_SCOPE" != master ]; then
    CANDIDATES="$CANDIDATES master"
  fi
  for scope in $CANDIDATES; do
    if engine_cache_try "$ENGINE_CACHE_ROOT/$scope/$ENGINE_CACHE_KEY"; then
      ENGINE_CACHE_STATE=hit
      ENGINE_CACHE_ENTRY="$ENGINE_CACHE_ROOT/$scope/$ENGINE_CACHE_KEY"
      break
    fi
  done
fi

if [ "$ENGINE_BOOTSTRAP" = true ]; then
  if [ "${GITHUB_REF:-}" != refs/heads/master ] ||
     [ "${GITHUB_EVENT_NAME:-}" != workflow_dispatch ] ||
     [ "$ENGINE_CACHE_ROOT" != '/Volumes/MacMini Work/engine-cache/backgammon-buddy-ios' ] ||
     [ -z "${GITHUB_RUN_ID:-}" ] || [ -z "${GITHUB_RUN_ATTEMPT:-}" ]; then
    echo '::error::Engine bootstrap is restricted to an explicit master dispatch on the Mac mini.'
    exit 1
  fi
  if [ "$(git -C "$GITHUB_WORKSPACE" rev-parse HEAD)" != "${GITHUB_SHA:-}" ]; then
    echo '::error::Bootstrap checkout does not match the dispatched master revision.'
    exit 1
  fi
  case "$BUILD_TEMP" in
    '/Volumes/MacMini Work/Tmp/backgammon-buddy-ios-'*/temp) ;;
    *) echo '::error::Bootstrap requires private run storage under the external Tmp directory.'; exit 1 ;;
  esac
fi

if [ -n "$ENGINE_CACHE_ROOT" ] && [ "$ENGINE_CACHE_STATE" != hit ] && [ "$ENGINE_BOOTSTRAP" != true ]; then
  echo "::error::No verified persistent Flutter engine cache matches $ENGINE_CACHE_KEY for $ENGINE_CACHE_SCOPE; provision that cache before running this Mac mini job. No source checkout was started."
  exit 1
fi

if [ "$ENGINE_BOOTSTRAP" = true ] && [ "$ENGINE_CACHE_STATE" != hit ]; then
  # Reserve a brand-new master entry atomically. An existing incomplete or
  # invalid entry is never overwritten or removed by this job.
  ENGINE_CACHE_ENTRY="$ENGINE_CACHE_ROOT/master/$ENGINE_CACHE_KEY"
  if [ -L '/Volumes/MacMini Work/engine-cache' ] || [ -L "$ENGINE_CACHE_ROOT" ] ||
     [ -L "$ENGINE_CACHE_ROOT/master" ]; then
    echo '::error::Engine cache parent must not be a symlink.'
    exit 1
  fi
  mkdir -p "$ENGINE_CACHE_ROOT/master"
  if ! mkdir -m 700 "$ENGINE_CACHE_ENTRY"; then
    echo "::error::Cache entry already exists; inspect it without deleting shared data: $ENGINE_CACHE_ENTRY"
    exit 1
  fi
  BOOTSTRAP_OWNER="$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"
  if ! [[ "$BOOTSTRAP_OWNER" =~ ^[0-9]+-[0-9]+$ ]]; then
    rmdir "$ENGINE_CACHE_ENTRY"
    echo '::error::Invalid bootstrap owner identity.'
    exit 1
  fi
  if ! printf '%s\n' "$BOOTSTRAP_OWNER" > "$ENGINE_CACHE_ENTRY/.bootstrap-owner"; then
    rm -f "$ENGINE_CACHE_ENTRY/.bootstrap-owner"
    rmdir "$ENGINE_CACHE_ENTRY"
    exit 1
  fi
  bootstrap_cleanup() {
    python3 "$GITHUB_WORKSPACE/tool/ios_engine_cache_cleanup.py" \
      --entry "$ENGINE_CACHE_ENTRY" --owner "$BOOTSTRAP_OWNER"
  }
  trap bootstrap_cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  FLUTTER_SOURCE="$ENGINE_CACHE_ENTRY/flutter-engine-source"
  DEPOT_TOOLS="$ENGINE_CACHE_ENTRY/depot_tools"
  set_engine_paths
  ENGINE_CACHE_STATE=bootstrap
fi

if [ "$ENGINE_CACHE_STATE" = hit ]; then
  echo "Reusing the verified Flutter engine build at $ENGINE_CACHE_ENTRY"
  FLUTTER_SOURCE="$ENGINE_CACHE_ENTRY/flutter-engine-source"
  set_engine_paths
  SDK_OVERLAY_JSON="$ENGINE_CACHE_ENTRY/sdk-stub-overlay.json"
fi

# The host Dart SDK checks need only the Flutter SDK, so they run before the
# long engine build rather than after it.
ACTUAL_HOST_ENGINE_REVISION="$(cat "$FLUTTER_ENGINE_STAMP")"
EXPECTED_DART_SDK_VERSION="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["dartSdkVersion"])' "$BUILD_TEMP/flutter-version.json")"
ACTUAL_DART_SDK_VERSION="$("$DART_SDK/bin/dart" --version 2>&1 | sed -E 's/^Dart SDK version: ([^ ]+).*/\1/')"
if [ "$ACTUAL_HOST_ENGINE_REVISION" != "$ENGINE_REVISION" ]; then
  echo "Flutter SDK engine stamp mismatch: expected $ENGINE_REVISION, cache has $ACTUAL_HOST_ENGINE_REVISION" >&2
  exit 1
fi
if [ "$ACTUAL_DART_SDK_VERSION" != "$EXPECTED_DART_SDK_VERSION" ]; then
  echo "Flutter host Dart SDK mismatch: expected $EXPECTED_DART_SDK_VERSION, cache has $ACTUAL_DART_SDK_VERSION" >&2
  exit 1
fi
test -x "$DART_SDK/bin/dart"
test -f "$DART_SDK/bin/snapshots/frontend_server_aot.dart.snapshot"

verify_engine_checkout() {
  ACTUAL_FRAMEWORK_REVISION="$(git -C "$FLUTTER_SOURCE" rev-parse HEAD)"
  ACTUAL_ENGINE_REVISION="$(cat "$FLUTTER_SOURCE/bin/internal/engine.version")"
  ACTUAL_ENGINE_SOURCE_CHECKOUT_REVISION="$(git -C "$ENGINE_SOURCE/flutter" rev-parse HEAD)"
  if [ "$ACTUAL_FRAMEWORK_REVISION" != "$FRAMEWORK_REVISION" ]; then
    echo "Flutter framework checkout mismatch: expected $FRAMEWORK_REVISION, got $ACTUAL_FRAMEWORK_REVISION" >&2
    exit 1
  fi
  if [ "$ACTUAL_ENGINE_REVISION" != "$ENGINE_REVISION" ]; then
    echo "Engine version mismatch: Flutter SDK expects $ENGINE_REVISION, checkout has $ACTUAL_ENGINE_REVISION" >&2
    exit 1
  fi
  if [ "$ACTUAL_ENGINE_SOURCE_CHECKOUT_REVISION" != "$FRAMEWORK_REVISION" ]; then
    echo "Engine source is not from the pinned Flutter checkout: expected $FRAMEWORK_REVISION, checkout has $ACTUAL_ENGINE_SOURCE_CHECKOUT_REVISION" >&2
    exit 1
  fi
  # engine.version names the Flutter-framework commit that last changed the
  # engine subtree; engine/src/flutter is part of this Flutter checkout, not a
  # separate Git repository. Compare the subtree trees at both pinned commits.
  # A cached checkout already holds that commit from its first build.
  if ! git -C "$FLUTTER_SOURCE" cat-file -e "$ENGINE_REVISION^{commit}" 2>/dev/null; then
    if [ "$ENGINE_CACHE_STATE" = hit ]; then
      echo "Cached engine is missing pinned engine commit $ENGINE_REVISION; refusing to modify the shared cache." >&2
      exit 1
    fi
    retry git -C "$FLUTTER_SOURCE" fetch --depth=1 origin "$ENGINE_REVISION"
  fi
  ENGINE_SOURCE_TREE_SHA="$(git -C "$FLUTTER_SOURCE" rev-parse "$FRAMEWORK_REVISION:engine")"
  ENGINE_VERSION_TREE_SHA="$(git -C "$FLUTTER_SOURCE" rev-parse "$ENGINE_REVISION:engine")"
  if [ "$ENGINE_SOURCE_TREE_SHA" != "$ENGINE_VERSION_TREE_SHA" ]; then
    echo "Engine source tree does not match engine.version $ENGINE_REVISION: expected tree $ENGINE_VERSION_TREE_SHA, checkout has $ENGINE_SOURCE_TREE_SHA" >&2
    exit 1
  fi
}


if [ "$ENGINE_CACHE_STATE" != hit ]; then
  if [ -e "$FLUTTER_SOURCE" ] || [ -e "$DEPOT_TOOLS" ]; then
    echo "Temporary Flutter engine paths already exist under $BUILD_TEMP" >&2
    exit 1
  fi
  git init "$FLUTTER_SOURCE"
  git -C "$FLUTTER_SOURCE" remote add origin https://github.com/flutter/flutter.git
  retry git -C "$FLUTTER_SOURCE" fetch --depth=1 origin "$FRAMEWORK_REVISION"
  git -C "$FLUTTER_SOURCE" checkout --detach FETCH_HEAD
  cp "$FLUTTER_SOURCE/engine/scripts/standard.gclient" "$FLUTTER_SOURCE/.gclient"

  git init "$DEPOT_TOOLS"
  git -C "$DEPOT_TOOLS" remote add origin https://chromium.googlesource.com/chromium/tools/depot_tools.git
  retry git -C "$DEPOT_TOOLS" fetch --depth=1 origin "$DEPOT_TOOLS_REVISION"
  git -C "$DEPOT_TOOLS" checkout --detach FETCH_HEAD
  export DEPOT_TOOLS_UPDATE=0
  export DEPOT_TOOLS_METRICS=0
  # This build runs on GitHub-hosted or self-hosted CI. depot_tools uses this
  # flag to run public gsutil downloads directly instead of invoking interactive
  # luci-auth, which is not installed on the runner.
  export SWARMING_HEADLESS=1
  # The Mac mini is not a LUCI bot and its depot_tools vpython package points at
  # LUCI's absent /Volumes/Work Python prefix. gsutil's public-download path uses
  # its bundled dependencies, so use the runner's managed Python as depot_tools'
  # documented bypass for this CI-only checkout.
  export VPYTHON_BYPASS="manually managed python not supported by chrome operations"
  test "$(git -C "$DEPOT_TOOLS" rev-parse HEAD)" = "$DEPOT_TOOLS_REVISION"
  git -C "$DEPOT_TOOLS" apply --check "$DEPOT_TOOLS_GSUTIL_PATCH"
  git -C "$DEPOT_TOOLS" apply "$DEPOT_TOOLS_GSUTIL_PATCH"
  grep -Fq 'os.path.join(THIS_DIR, "vpython3")' "$DEPOT_TOOLS/gsutil.py"
  # depot_tools prepends its own python3 wrapper to PATH. Point that name at the
  # managed 3.11 interpreter so vpython's CI bypass and gclient use the same one.
  PYTHON311="$(command -v python3.11)"
  PYTHON3_SHIM_DIR="$BUILD_TEMP/python3-shim"
  mkdir -p "$PYTHON3_SHIM_DIR"
  ln -sf "$PYTHON311" "$PYTHON3_SHIM_DIR/python3"
  export PATH="$PYTHON3_SHIM_DIR:$DEPOT_TOOLS:$DEPOT_TOOLS/.cipd_bin:$PATH"
  python3 -c 'import enum; assert hasattr(enum, "StrEnum"); print("depot_tools Python", __import__("sys").version)'
  DEPOT_TOOLS_DIR="$DEPOT_TOOLS" "$DEPOT_TOOLS/ensure_bootstrap"
  command -v vpython3 >/dev/null || {
    echo "depot_tools vpython3 is missing from PATH: $PATH" >&2
    exit 1
  }
  (
    cd "$FLUTTER_SOURCE"
    retry gclient sync --no-history --nohooks --verbose
    gclient runhooks
  )
  test -f "$DEPOT_TOOLS/python3_bin_reldir.txt"
  test "$(git -C "$DEPOT_TOOLS" rev-parse HEAD)" = "$DEPOT_TOOLS_REVISION"
  verify_engine_checkout

  git -C "$ENGINE_SOURCE/flutter" apply --check \
    "$ENGINE_PATCH"
  git -C "$ENGINE_SOURCE/flutter" apply \
    "$ENGINE_PATCH"
  git -C "$ENGINE_SOURCE/flutter" diff --check

  python3 "$ENGINE_SOURCE/flutter/tools/gn" \
    --ios --runtime-mode=release --no-dart-secure-socket
  # Keep Flutter's host engine-artifact targets in the GN graph: the release
  # asset bundler needs const_finder and font-subset. We still build only the
  # explicit tools below, rather than the broad default artifact set.
  python3 "$ENGINE_SOURCE/flutter/tools/gn" \
    --runtime-mode=release --mac-cpu arm64
  test -f "$HOST_OUT/args.gn"
  python3 "$GITHUB_WORKSPACE/tool/ios_sdk_stub_overlay.py" \
    --overlay-dir "$BUILD_TEMP/sdk-stub-overlay" \
    --ninja-dir "$ENGINE_SOURCE/out/ios_release" --ninja-dir "$HOST_OUT" \
    > "$SDK_OVERLAY_JSON"
  HOST_TARGETS="$BUILD_TEMP/flutter-host-targets.txt"
  ninja -C "$HOST_OUT" -t targets all > "$HOST_TARGETS"
  for target in \
    flutter/tools/const_finder:const_finder \
    flutter/tools/font_subset:_font-subset \
    flutter/impeller/compiler:impellerc \
    flutter/impeller/tessellator:tessellator_shared; do
    if ! grep -Eq "^${target}:" "$HOST_TARGETS"; then
      echo "Pinned host target missing from generated Ninja graph: $target" >&2
      exit 1
    fi
  done
  echo 'Building the iOS release engine and its target-local gen_snapshot.'
  ninja -C "$ENGINE_SOURCE/out/ios_release"

  # Flutter's release build needs host Impeller tools. Build only those two
  # targets from the same pinned engine source instead of relying on host tools
  # that may not be published for the runner's architecture.
  if [ -e "$HOST_OUT/dart-sdk" ]; then
    echo "Expected a no-build host GN output, found $HOST_OUT/dart-sdk" >&2
    exit 1
  fi
  ln -s "$DART_SDK" "$HOST_OUT/dart-sdk"
  echo 'Building the pinned host const finder, font subsetter, Impeller compiler, and tessellator targets.'
  ninja -C "$HOST_OUT" \
    flutter/tools/const_finder:const_finder \
    flutter/tools/font_subset:_font-subset \
    flutter/impeller/compiler:impellerc \
    flutter/impeller/tessellator:tessellator_shared


else
  # The host GN output links the Flutter SDK's Dart SDK; point it at this
  # run's SDK, whose version and engine stamp were checked above.
  if [ ! -L "$HOST_OUT/dart-sdk" ]; then
    echo "Cached host GN output has no dart-sdk link: $HOST_OUT/dart-sdk" >&2
    exit 1
  fi
  if [ "$(cd "$HOST_OUT/dart-sdk" && pwd -P)" != "$(cd "$DART_SDK" && pwd -P)" ]; then
    echo "Cached host Dart SDK link does not match the pinned Flutter SDK; refusing to modify the shared cache." >&2
    exit 1
  fi
fi


verify_engine_checkout
# The engine source carries the TLS patch (true on both paths).
git -C "$ENGINE_SOURCE/flutter" apply --reverse --check "$ENGINE_PATCH"
test -f "$IOS_ARGS"
if ! grep -Eq '^[[:space:]]*dart_disable_secure_socket = true[[:space:]]*$' "$IOS_ARGS"; then
  echo "Pinned iOS engine args do not disable Dart secure sockets: $IOS_ARGS" >&2
  exit 1
fi
test -x "$IOS_GEN_SNAPSHOT"
HOST_CONST_FINDER="$HOST_OUT/gen/const_finder.dart.snapshot"
HOST_FONT_SUBSET="$HOST_OUT/font-subset"
HOST_IMPELLERC="$HOST_OUT/impellerc"
HOST_TESSELLATOR="$HOST_OUT/libtessellator.dylib"
if [ ! -f "$HOST_CONST_FINDER" ] || [ ! -x "$HOST_FONT_SUBSET" ] || [ ! -x "$HOST_IMPELLERC" ] || [ ! -f "$HOST_TESSELLATOR" ]; then
  echo "Pinned host targets did not produce const_finder.dart.snapshot, font-subset, impellerc, and libtessellator in $HOST_OUT" >&2
  exit 1
fi
verify_arm64_arch() {
  local binary="$1"
  local architectures
  architectures="$(lipo -archs "$binary")"
  if ! grep -qw arm64 <<< "$architectures"; then
    echo "Expected an arm64 host tool at $binary; lipo reported: $architectures" >&2
    return 1
  fi
}
verify_arm64_arch "$HOST_IMPELLERC"
verify_arm64_arch "$HOST_TESSELLATOR"

if [ "$ENGINE_CACHE_STATE" = bootstrap ]; then
  # Publish only after the pinned trees, patch, GN profile and required tools
  # passed. Until the last marker is written, ordinary jobs cannot use it.
  engine_output_digests > "$ENGINE_CACHE_ENTRY/outputs.sha256"
  printf '%s\n' "$DEPOT_TOOLS_REVISION" > "$ENGINE_CACHE_ENTRY/depot_tools_revision"
  cp "$SDK_OVERLAY_JSON" "$ENGINE_CACHE_ENTRY/sdk-stub-overlay.json"
  engine_cache_contents_valid "$ENGINE_CACHE_ENTRY"
  touch "$ENGINE_CACHE_ENTRY/complete"
  SDK_OVERLAY_JSON="$ENGINE_CACHE_ENTRY/sdk-stub-overlay.json"
  ENGINE_CACHE_STATE=stored
  echo "Stored verified master Flutter engine cache at $ENGINE_CACHE_ENTRY"
fi

XCODE_VERSION="$(xcodebuild -version | tr '\n' ' ')"
ACTUAL_DEPOT_TOOLS_REVISION="$(if [ -d "$DEPOT_TOOLS/.git" ]; then git -C "$DEPOT_TOOLS" rev-parse HEAD; else cat "$ENGINE_CACHE_ENTRY/depot_tools_revision"; fi)"
IOS_SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
PATCH_SHA256="$(shasum -a 256 "$ENGINE_PATCH" | awk '{print $1}')"
DEPOT_TOOLS_GSUTIL_PATCH_SHA256="$(shasum -a 256 "$DEPOT_TOOLS_GSUTIL_PATCH" | awk '{print $1}')"
IOS_GEN_SNAPSHOT_SHA256="$(shasum -a 256 "$IOS_GEN_SNAPSHOT" | awk '{print $1}')"
HOST_IMPELLERC_SHA256="$(shasum -a 256 "$HOST_IMPELLERC" | awk '{print $1}')"
HOST_TESSELLATOR_SHA256="$(shasum -a 256 "$HOST_TESSELLATOR" | awk '{print $1}')"
HOST_CONST_FINDER_SHA256="$(shasum -a 256 "$HOST_CONST_FINDER" | awk '{print $1}')"
HOST_FONT_SUBSET_SHA256="$(shasum -a 256 "$HOST_FONT_SUBSET" | awk '{print $1}')"
HOST_DART_SHA256="$(shasum -a 256 "$DART_SDK/bin/dart" | awk '{print $1}')"
REPOSITORY_REVISION="${GITHUB_SHA:-$(git -C "$GITHUB_WORKSPACE" rev-parse HEAD)}"
PACKAGE_RESOLVED_SHA256="$(shasum -a 256 "$GITHUB_WORKSPACE/app/ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved" | awk '{print $1}')"
cat > "$PROFILE" <<EOF
repository_revision=$REPOSITORY_REVISION
package_resolved_sha256=$PACKAGE_RESOLVED_SHA256
flutter_version=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["frameworkVersion"])' "$BUILD_TEMP/flutter-version.json")
framework_revision=$FRAMEWORK_REVISION
engine_revision=$ENGINE_REVISION
engine_source_checkout_revision=$ACTUAL_ENGINE_SOURCE_CHECKOUT_REVISION
engine_source_tree_sha=$ENGINE_SOURCE_TREE_SHA
engine_version_engine_tree_sha=$ENGINE_VERSION_TREE_SHA
depot_tools_revision=$ACTUAL_DEPOT_TOOLS_REVISION
xcode=$XCODE_VERSION
ios_sdk=$IOS_SDK_VERSION
target_gn_args=--ios --runtime-mode=release --no-dart-secure-socket
target_dart_disable_secure_socket=true
host_gn_args=--runtime-mode=release --mac-cpu arm64
host_engine_revision=$ACTUAL_HOST_ENGINE_REVISION
host_artifact_directory=out/host_release_arm64
host_artifact_source=pinned_engine_source
host_gn_targets=flutter/tools/const_finder:const_finder,flutter/tools/font_subset:_font-subset,flutter/impeller/compiler:impellerc,flutter/impeller/tessellator:tessellator_shared
host_dart_sdk_version=$ACTUAL_DART_SDK_VERSION
host_dart_sha256=$HOST_DART_SHA256
host_impellerc_sha256=$HOST_IMPELLERC_SHA256
host_libtessellator_sha256=$HOST_TESSELLATOR_SHA256
host_const_finder_sha256=$HOST_CONST_FINDER_SHA256
host_font_subset_sha256=$HOST_FONT_SUBSET_SHA256
ios_gen_snapshot_sha256=$IOS_GEN_SNAPSHOT_SHA256
engine_patch_sha256=$PATCH_SHA256
depot_tools_gsutil_patch_sha256=$DEPOT_TOOLS_GSUTIL_PATCH_SHA256
engine_cache=$ENGINE_CACHE_STATE
engine_cache_key=$ENGINE_CACHE_KEY
sdk_stub_overlay_sha256=$(shasum -a 256 "$SDK_OVERLAY_JSON" | awk '{print $1}')
EOF
cat "$PROFILE" >> "$GITHUB_STEP_SUMMARY"
echo "FLUTTER_ENGINE_SRC_PATH=$ENGINE_SOURCE" >> "$GITHUB_ENV"
echo "FLUTTER_ENGINE_PROFILE=$PROFILE" >> "$GITHUB_ENV"
