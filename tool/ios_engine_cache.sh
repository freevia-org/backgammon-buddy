#!/usr/bin/env bash
# Read-only validation of one pre-provisioned Flutter engine cache entry.
engine_cache_contents_valid() {
  local entry="$1"
  [ -s "$entry/outputs.sha256" ] || return 1
  if (cd "$entry/flutter-engine-source/engine/src/out" &&
        shasum -a 256 --check --status "$entry/outputs.sha256") &&
     [ "$(cat "$entry/depot_tools_revision")" = "$DEPOT_TOOLS_REVISION" ] &&
     git -C "$entry/flutter-engine-source/engine/src/flutter" apply --reverse --check "$ENGINE_PATCH" &&
     [ -f "$entry/sdk-stub-overlay.json" ]; then
    return 0
  fi
  echo "::warning::Cached Flutter engine at $entry failed verification; leaving it untouched."
  return 1
}

engine_cache_try() {
  [ -f "$1/complete" ] && engine_cache_contents_valid "$1"
}
